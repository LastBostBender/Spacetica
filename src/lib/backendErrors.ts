type ErrorShape = {
  code?: string;
  message?: string;
  status?: number;
  statusCode?: number;
};

function errorShape(error: unknown): ErrorShape {
  if (error && typeof error === "object") return error as ErrorShape;
  if (typeof error === "string") return { message: error };
  return {};
}

function isSessionReplaced(error: ErrorShape): boolean {
  return (error.message ?? "").toLowerCase().includes("spacetica_session_replaced");
}

function isPermissionDenied(error: ErrorShape): boolean {
  const message = (error.message ?? "").toLowerCase();
  return error.code === "42501" || message.includes("permission denied");
}

function isSessionAuthorizationFailure(error: ErrorShape): boolean {
  const { code = "", message = "", status, statusCode } = error;
  const text = message.toLowerCase();
  const responseStatus = status ?? statusCode;

  return (
    isSessionReplaced(error) ||
    isPermissionDenied(error) ||
    responseStatus === 401 ||
    responseStatus === 403 ||
    code === "PGRST301" ||
    code === "PGRST302" ||
    code === "PT401" ||
    /jwt expired|invalid jwt|not authenticated|unauthorized/.test(text)
  );
}

export function isAuthOrRateLimitError(error: unknown): boolean {
  const shape = errorShape(error);
  if (isSessionAuthorizationFailure(shape)) return true;

  const { code = "", message = "", status, statusCode } = shape;
  const text = message.toLowerCase();
  return (
    status === 429 ||
    statusCode === 429 ||
    code === "over_request_rate_limit" ||
    /request rate limit|too many requests/.test(text)
  );
}

export function backendErrorMessage(error: unknown, fallback: string): string {
  const shape = errorShape(error);
  const { code = "", message = "", status, statusCode } = shape;
  const text = message.toLowerCase();
  const responseStatus = status ?? statusCode;

  if (isSessionAuthorizationFailure(shape)) return "";

  if (
    responseStatus === 429 ||
    code === "over_request_rate_limit" ||
    text.includes("request rate limit") ||
    text.includes("too many requests")
  ) {
    return "El acceso está temporalmente limitado. Espera unos segundos y vuelve a intentarlo.";
  }

  if (
    text.includes("failed to fetch") ||
    text.includes("networkerror") ||
    text.includes("fetch failed") ||
    text.includes("load failed")
  ) {
    return "No se pudo conectar con los servicios del juego. Comprueba la conexión y vuelve a intentarlo.";
  }

  if (responseStatus !== undefined && responseStatus >= 500) {
    return "El servidor no pudo completar la operación. Vuelve a intentarlo.";
  }

  return fallback;
}
