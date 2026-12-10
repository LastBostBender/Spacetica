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

export function isAuthOrRateLimitError(error: unknown): boolean {
  const shape = errorShape(error);
  if (isSessionReplaced(shape)) return true;

  // PostgreSQL 42501 can be an ordinary object/table privilege failure.
  // It should pause the affected poller, but must not be interpreted as
  // evidence that the player's Auth session has expired.
  if (isPermissionDenied(shape)) return true;

  const { code = "", message = "", status, statusCode } = shape;
  const text = message.toLowerCase();
  return (
    status === 401 ||
    status === 403 ||
    status === 429 ||
    statusCode === 401 ||
    statusCode === 403 ||
    statusCode === 429 ||
    code === "PGRST301" ||
    code === "PGRST302" ||
    code === "PT401" ||
    code === "over_request_rate_limit" ||
    /jwt expired|invalid jwt|request rate limit|too many requests|not authenticated|unauthorized/.test(text)
  );
}

export function backendErrorMessage(error: unknown, fallback: string): string {
  const shape = errorShape(error);
  const { code = "", message = "", status, statusCode } = shape;
  const text = message.toLowerCase();
  const responseStatus = status ?? statusCode;

  if (isSessionReplaced(shape)) {
    return "Tu sesión se cerró porque iniciaste sesión en otro dispositivo. Vuelve a acceder para continuar aquí.";
  }

  if (isPermissionDenied(shape)) {
    return "El servidor rechazó esta operación por falta de permisos. Tu sesión no se ha cerrado.";
  }

  if (
    responseStatus === 429 ||
    code === "over_request_rate_limit" ||
    text.includes("request rate limit") ||
    text.includes("too many requests")
  ) {
    return "El acceso está temporalmente limitado. Espera unos segundos y vuelve a intentarlo.";
  }

  if (
    code === "PT401" ||
    code === "PGRST301" ||
    code === "PGRST302" ||
    responseStatus === 401 ||
    responseStatus === 403 ||
    /jwt expired|invalid jwt|not authenticated|unauthorized/.test(text)
  ) {
    return "La sesión ha caducado o ha sido revocada. Vuelve a iniciar sesión.";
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
