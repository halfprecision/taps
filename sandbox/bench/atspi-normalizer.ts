export interface RawAtSpiBounds {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

export interface RawAtSpiNode {
  readonly role?: string;
  readonly name?: string;
  readonly value?: string;
  readonly bounds?: RawAtSpiBounds | null;
  readonly states?: readonly string[];
  readonly children?: readonly RawAtSpiNode[];
}

export interface NormalizedNode {
  readonly id: string;
  readonly role: string;
  readonly name: string;
  readonly value?: string;
  readonly bounds: RawAtSpiBounds;
  readonly center: { readonly x: number; readonly y: number };
  readonly states: readonly string[];
}

export interface AtSpiSnapshot {
  readonly version: 1;
  readonly capturedAt: string;
  readonly app: string;
  readonly nodes: readonly NormalizedNode[];
}

export interface NormalizeOptions {
  readonly app?: string;
  readonly capturedAt?: string;
  readonly maxDepth?: number;
  readonly maxNodes?: number;
  readonly maxNameLength?: number;
  readonly maxValueLength?: number;
  readonly requireVisible?: boolean;
}

const ROLE_ALIASES: Readonly<Record<string, string>> = {
  "push button": "button",
  entry: "textbox",
  text: "textbox",
  "password text": "password",
  "combo box": "combobox",
  "check box": "checkbox",
  "radio button": "radio",
  "menu item": "menuitem",
  "page tab": "tab",
  "list item": "listitem",
  "toggle button": "switch",
  "spin button": "spinbutton",
  slider: "slider",
  link: "link",
  dialog: "dialog",
  alert: "dialog",
  heading: "heading",
  "status bar": "status",
  statusbar: "status",
  status: "status",
  "search box": "textbox",
  searchbox: "textbox",
};

const INTERACTIVE_ROLES = new Set([
  "button",
  "checkbox",
  "combobox",
  "link",
  "listitem",
  "menuitem",
  "option",
  "password",
  "radio",
  "slider",
  "spinbutton",
  "switch",
  "tab",
  "textbox",
  "treeitem",
]);

export function normalizeRole(rawRole: string): string {
  const cleaned = rawRole
    .trim()
    .toLowerCase()
    .replace(/[_-]+/g, " ")
    .replace(/\s+/g, " ");
  return ROLE_ALIASES[cleaned] ?? cleaned;
}

function normalizeStates(rawStates: readonly string[] | undefined): readonly string[] {
  if (!Array.isArray(rawStates)) return [];
  const unique = new Set<string>();
  for (const state of rawStates) {
    if (typeof state !== "string") continue;
    const normalized = state.trim().toLowerCase();
    if (normalized !== "") unique.add(normalized);
  }
  return [...unique].sort();
}

function readBounds(rawBounds: RawAtSpiBounds | null | undefined): RawAtSpiBounds | null {
  if (rawBounds === null || rawBounds === undefined) return null;
  const { x, y, width, height } = rawBounds;
  if (
    typeof x !== "number" ||
    typeof y !== "number" ||
    typeof width !== "number" ||
    typeof height !== "number"
  ) {
    return null;
  }
  if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(width) || !Number.isFinite(height)) {
    return null;
  }
  if (width <= 0 || height <= 0) return null;
  return { x, y, width, height };
}

function positiveLimit(value: number | undefined, fallback: number): number {
  if (value === undefined || !Number.isFinite(value) || value < 0) return fallback;
  return Math.floor(value);
}

export function normalizeAtSpiTree(root: RawAtSpiNode, options: NormalizeOptions = {}): AtSpiSnapshot {
  const maxDepth = positiveLimit(options.maxDepth, 25);
  const maxNodes = positiveLimit(options.maxNodes, 500);
  const maxNameLength = positiveLimit(options.maxNameLength, 120);
  const maxValueLength = positiveLimit(options.maxValueLength, 120);
  const requireVisible = options.requireVisible !== false;

  const nodes: NormalizedNode[] = [];

  const visit = (node: RawAtSpiNode, depth: number): void => {
    if (nodes.length >= maxNodes) return;
    if (depth > maxDepth) return;
    if (node === null || typeof node !== "object") return;

    const rawRole = typeof node.role === "string" ? node.role : "";
    const role = normalizeRole(rawRole);
    const rawStates = Array.isArray(node.states) ? node.states : [];
    const statesPresent = Array.isArray(node.states);
    const states = normalizeStates(rawStates);
    const bounds = readBounds(node.bounds);
    const baseName = typeof node.name === "string" ? node.name.trim() : "";
    const rawValue = typeof node.value === "string" ? node.value.trim() : "";

    const explicitHidden = states.includes("hidden") || states.includes("invisible");
    const hasVisibleState = states.includes("visible") || states.includes("showing");
    const visibilityOk =
      !explicitHidden && (!requireVisible || !statesPresent || hasVisibleState);
    const isInteractive = INTERACTIVE_ROLES.has(role);
    const isNamedLandmark =
      ((role === "heading" || role === "dialog") && baseName !== "") ||
      (role === "status" && (baseName !== "" || rawValue !== ""));
    const eligible = bounds !== null && visibilityOk && (isInteractive || isNamedLandmark);

    if (eligible && bounds !== null) {
      const name = baseName.slice(0, maxNameLength);
      const value = rawValue === "" ? undefined : rawValue.slice(0, maxValueLength);
      const normalized: NormalizedNode = {
        id: `n${nodes.length + 1}`,
        role,
        name,
        ...(value !== undefined ? { value } : {}),
        bounds,
        center: {
          x: Math.round(bounds.x + bounds.width / 2),
          y: Math.round(bounds.y + bounds.height / 2),
        },
        states,
      };
      nodes.push(normalized);
    }

    if (nodes.length >= maxNodes) return;
    if (depth >= maxDepth) return;
    const children = Array.isArray(node.children) ? node.children : [];
    for (const child of children) {
      if (nodes.length >= maxNodes) break;
      visit(child, depth + 1);
    }
  };

  visit(root, 0);

  return {
    version: 1,
    capturedAt: options.capturedAt ?? new Date().toISOString(),
    app: options.app ?? "chromium",
    nodes,
  };
}

export function formatSnapshotCompact(snapshot: AtSpiSnapshot): string {
  return snapshot.nodes
    .map((node) => {
      const bounds = `[${node.bounds.x},${node.bounds.y},${node.bounds.width},${node.bounds.height}]`;
      const center = `[${node.center.x},${node.center.y}]`;
      const states = node.states.length > 0 ? node.states.join(",") : "none";
      const valuePart = node.value !== undefined ? ` value=${JSON.stringify(node.value)}` : "";
      return `${node.id} ${node.role} ${JSON.stringify(node.name)} bounds=${bounds} center=${center} states=${states}${valuePart}`;
    })
    .join("\n");
}

export function estimateTokenCount(text: string): number {
  return Math.ceil(text.length / 4);
}
