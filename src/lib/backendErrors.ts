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

export function isAuthOrRateLimitError(error: unknown): boolean {
  const { code = "", message = "", status, statusCode } = errorShape(error);
  const text = message.toLowerCase();
  const replacedSession = text.includes("spacetica_session_replaced");
  return (
    replacedSession ||
    code === "PT401" ||
    status === 401 ||
    status === 403 ||
    status === 429 ||
    statusCode === 401 ||
    statusCode === 403 ||
    statusCode === 429 ||
    code === "42501" ||
    code === "PGRST301" ||
    code === "PGRST302" ||
    code === "over_request_rate_limit" ||
    /jwt expired|invalid jwt|permission denied|request rate limit|too many requests|not authenticated|unauthorized/.test(text)
  );
}

export function backendErrorMessage(error: unknown, fallback: string): string {
  const { code = "", message = "", status, statusCode } = errorShape(error);
  const text = message.toLowerCase();
  const responseStatus = status ?? statusCode;

  if (text.includes("spacetica_session_replaced")) {
    return "Tu sesión se cerró porque iniciaste sesión en otro dispositivo. Vuelve a acceder para continuar aquí.";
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
    responseStatus === 401 ||
    responseStatus === 403 ||
    code === "42501" ||
    code === "PGRST301" ||
    code === "PGRST302" ||
    /jwt expired|invalid jwt|permission denied|not authenticated|unauthorized/.test(text)
  ) {
    return "La sesión ha perdido autorización. Vuelve a iniciar sesión.";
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
