export class ApiError extends Error {
  override readonly name = "ApiError";
  readonly status: number;
  readonly code: string;
  readonly headers: Record<string, string>;

  constructor(status: number, code: string, message: string, headers: Record<string, string> = {}) {
    super(message);
    this.status = status;
    this.code = code;
    this.headers = headers;
  }
}

export function errorResponse(error: ApiError): Response {
  return Response.json({ error: error.code, message: error.message }, { status: error.status, headers: error.headers });
}

export function notFound(): ApiError {
  return new ApiError(404, "not_found", "Not found.");
}

export function methodNotAllowed(allowed: readonly string[]): ApiError {
  return new ApiError(405, "method_not_allowed", "Method not allowed.", { Allow: allowed.join(", ") });
}
