import type { Database } from "bun:sqlite";
import { SEARCH_TYPES, globalSearch, type SearchTypeParam } from "../store/search.ts";
import { authorizeToken } from "./admin-auth.ts";
import { methodNotAllowed } from "./errors.ts";
import { invalidRequest } from "./validate.ts";

export interface SearchRouteDeps {
  readonly db: Database;
  readonly adminToken?: string | undefined;
}

const SEARCH_TYPES_MESSAGE =
  'Query parameter "types" must be a comma-separated list of chats, messages, pages, tasks, memories.';

function isSearchType(value: string): value is SearchTypeParam {
  return (SEARCH_TYPES as readonly string[]).includes(value);
}

export class SearchRoutes {
  private readonly db: Database;
  private readonly adminToken: string | undefined;

  constructor(deps: SearchRouteDeps) {
    this.db = deps.db;
    this.adminToken = deps.adminToken;
  }

  handle(request: Request, url: URL, method: string): Response {
    if (method !== "GET") throw methodNotAllowed(["GET"]);
    authorizeToken(request, this.adminToken, "This server needs an admin token to search.");

    const rawQuery = url.searchParams.get("q") ?? "";
    const query = rawQuery.trim();
    if (query.length > 500) {
      throw invalidRequest('Query parameter "q" must be at most 500 characters.');
    }

    const rawTypes = url.searchParams.get("types");
    let types: SearchTypeParam[];
    if (rawTypes === null || rawTypes === "") {
      types = [...SEARCH_TYPES];
    } else {
      const selected: SearchTypeParam[] = [];
      for (const part of rawTypes.split(",")) {
        const trimmed = part.trim();
        if (trimmed === "" || !isSearchType(trimmed)) {
          throw invalidRequest(SEARCH_TYPES_MESSAGE);
        }
        if (!selected.includes(trimmed)) selected.push(trimmed);
      }
      types = selected;
    }

    const rawLimit = url.searchParams.get("limit");
    let limit = 20;
    if (rawLimit !== null && rawLimit !== "") {
      if (!/^\d+$/.test(rawLimit)) {
        throw invalidRequest('Query parameter "limit" must be a whole number.');
      }
      limit = Number(rawLimit);
      if (limit < 1 || limit > 50) {
        throw invalidRequest('Query parameter "limit" must be between 1 and 50.');
      }
    }

    if (query === "") return Response.json({ query: "", results: [] });

    const results = globalSearch(this.db, query, { types, limit });
    return Response.json({ query, results });
  }
}
