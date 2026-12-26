import { randomUUID } from "node:crypto";
import {
  closeSync,
  lstatSync,
  mkdirSync,
  openSync,
  readSync,
  unlinkSync,
  writeSync,
} from "node:fs";
import { dirname, resolve } from "node:path";

const STORAGE_NAME = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** Whether a stored name is a lowercase UUID; other values are never treated as paths. */
export function isValidStorageName(name: string): boolean {
  return STORAGE_NAME.test(name);
}

export interface OpenedAttachmentFile {
  readonly file: ReturnType<typeof Bun.file>;
  readonly size: number;
}

interface FileError {
  readonly code?: string;
}

/**
 * Files on disk for attachments. Names are random lowercase UUIDs with no
 * extension, stored directly inside one resolved directory. Files are created
 * exclusively with mode 0600; the directory is created lazily with mode 0700.
 */
export class AttachmentFiles {
  readonly maxBytes: number;
  private readonly directory: string;

  constructor(directory: string, maxBytes: number) {
    this.directory = resolve(directory);
    this.maxBytes = maxBytes;
  }

  /** Writes the bytes under a new UUID name and returns that name. */
  write(bytes: Uint8Array): string {
    mkdirSync(this.directory, { recursive: true, mode: 0o700 });
    const name = randomUUID();
    const path = this.resolvePath(name);
    let fd: number | undefined;
    let created = false;
    try {
      fd = openSync(path, "wx", 0o600);
      created = true;
      let offset = 0;
      while (offset < bytes.length) {
        const written = writeSync(fd, bytes, offset, bytes.length - offset);
        if (written <= 0) throw new Error("Could not write the attachment.");
        offset += written;
      }
      closeSync(fd);
      fd = undefined;
      return name;
    } catch (error) {
      if (fd !== undefined) {
        try {
          closeSync(fd);
        } catch {
          // The descriptor is already unusable.
        }
      }
      if (created) {
        try {
          unlinkSync(path);
        } catch {
          // Nothing more can be removed.
        }
      }
      throw error;
    }
  }

  private resolvePath(name: string): string {
    if (!isValidStorageName(name)) throw new Error("Invalid attachment file name.");
    const full = resolve(this.directory, name);
    if (dirname(full) !== this.directory) throw new Error("Invalid attachment file path.");
    return full;
  }

  /** Opens a regular file without following symlinks; null when missing or not a file. */
  open(name: string): OpenedAttachmentFile | null {
    const path = this.resolvePath(name);
    let stat: ReturnType<typeof lstatSync>;
    try {
      stat = lstatSync(path);
    } catch {
      return null;
    }
    if (!stat.isFile() || stat.isSymbolicLink()) return null;
    return { file: Bun.file(path), size: stat.size };
  }

  /** Reads up to `limit` bytes from the start of the file; null on any failure. */
  read(name: string, limit?: number): Uint8Array | null {
    try {
      const path = this.resolvePath(name);
      const stat = lstatSync(path);
      if (!stat.isFile() || stat.isSymbolicLink()) return null;
      const wanted =
        limit === undefined ? stat.size : Math.max(0, Math.min(stat.size, Math.floor(limit)));
      const fd = openSync(path, "r");
      try {
        const out = new Uint8Array(wanted);
        let offset = 0;
        while (offset < wanted) {
          const count = readSync(fd, out, offset, wanted - offset, offset);
          if (count <= 0) break;
          offset += count;
        }
        return offset === wanted ? out : out.slice(0, offset);
      } finally {
        closeSync(fd);
      }
    } catch {
      return null;
    }
  }

  /** Removes the file; a missing file is fine, other failures throw. */
  remove(name: string): void {
    const path = this.resolvePath(name);
    try {
      unlinkSync(path);
    } catch (error) {
      if ((error as FileError).code === "ENOENT") return;
      throw error;
    }
  }
}
