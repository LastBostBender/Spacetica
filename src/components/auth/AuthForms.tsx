import { useState, type FormEvent } from "react";
import { Link, useNavigate } from "react-router-dom";
import { ArrowRight, ArrowUpRight, MailCheck } from "lucide-react";
import { supabase } from "../../lib/supabase";
import {
  getAuthCallbackUrl,
  getUserEntryRoute,
  withWindowContext,
} from "../../lib/navigation";
import { Button, TextField } from "../ui";

export function OAuthButtons() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function signInWithGoogle() {
    setBusy(true);
    setError(null);
    const { error: authError } = await supabase.auth.signInWithOAuth({
      provider: "google",
      options: { redirectTo: getAuthCallbackUrl() },
    });
    if (authError) {
      setError(authError.message);
      setBusy(false);
    }
  }

  return (
    <div className="space-y-3">
      <Button variant="secondary" className="w-full" onClick={signInWithGoogle} disabled={busy}>
        {busy ? "Conectando…" : "Continuar con Google"}
        <ArrowUpRight size={16} strokeWidth={1.5} />
      </Button>
      {error ? <p role="alert" className="text-xs text-swissred">{error}</p> : null}
    </div>
  );
}

export function LoginForm() {
  const navigate = useNavigate();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const { data, error: authError } = await supabase.auth.signInWithPassword({
        email: email.trim(),
        password,
      });
      if (authError) throw authError;
      navigate(withWindowContext(await getUserEntryRoute(data.user.id)), { replace: true });
    } catch (submitError) {
      setError(submitError instanceof Error ? submitError.message : "No se pudo iniciar sesión.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-7">
      <form className="space-y-6" onSubmit={handleSubmit}>
        <TextField label="Correo electrónico" name="email" type="email" autoComplete="email" value={email} onChange={(event) => setEmail(event.target.value)} required />
        <TextField label="Contraseña" name="password" type="password" autoComplete="current-password" value={password} onChange={(event) => setPassword(event.target.value)} required />
        {error ? <p role="alert" className="text-sm text-swissred">{error}</p> : null}
        <Button type="submit" className="w-full" disabled={busy}>
          {busy ? "Accediendo…" : "Entrar"} <ArrowRight size={16} strokeWidth={1.5} />
        </Button>
      </form>
      <div className="flex items-center gap-4 text-[10px] uppercase tracking-[0.18em] text-muted">
        <span className="h-px flex-1 bg-hairline" /><span>O utiliza</span><span className="h-px flex-1 bg-hairline" />
      </div>
      <OAuthButtons />
      <p className="text-sm text-muted">
        ¿Aún no tienes cuenta?{" "}
        <Link to={withWindowContext("/register")} className="font-semibold text-carbon underline decoration-swissred decoration-2 underline-offset-4">Regístrate</Link>
      </p>
    </div>
  );
}

export function RegisterForm() {
  const navigate = useNavigate();
  const [username, setUsername] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirmationPending, setConfirmationPending] = useState(false);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const { data, error: authError } = await supabase.auth.signUp({
        email: email.trim(),
        password,
        options: {
          data: { username: username.trim().toLowerCase() },
          emailRedirectTo: getAuthCallbackUrl(),
        },
      });
      if (authError) throw authError;
      if (data.session && data.user) {
        navigate(withWindowContext(await getUserEntryRoute(data.user.id)), { replace: true });
      } else {
        setConfirmationPending(true);
      }
    } catch (submitError) {
      setError(submitError instanceof Error ? submitError.message : "No se pudo crear la cuenta.");
    } finally {
      setBusy(false);
    }
  }

  if (confirmationPending) {
    return (
      <div className="space-y-5">
        <MailCheck size={28} strokeWidth={1.5} />
        <h2 className="text-2xl font-semibold tracking-swiss">Confirma tu correo</h2>
        <p className="text-sm leading-6 text-muted">Hemos enviado un enlace de confirmación. Activa tu cuenta desde ese correo y después inicia sesión.</p>
        <Link to={withWindowContext("/login")} className="inline-flex items-center gap-2 text-xs font-semibold uppercase tracking-[0.14em] underline decoration-swissred decoration-2 underline-offset-4">
          Ir al acceso <ArrowRight size={14} />
        </Link>
      </div>
    );
  }

  return (
    <div className="space-y-7">
      <form className="space-y-6" onSubmit={handleSubmit}>
        <TextField
          label="Nombre de comandante"
          name="username"
          autoComplete="username"
          minLength={3}
          maxLength={24}
          pattern="[A-Za-z0-9_]{3,24}"
          title="Usa entre 3 y 24 letras, números o guiones bajos."
          value={username}
          onChange={(event) => setUsername(event.target.value)}
          hint="Entre 3 y 24 caracteres: letras, números y guion bajo."
          required
        />
        <TextField label="Correo electrónico" name="email" type="email" autoComplete="email" value={email} onChange={(event) => setEmail(event.target.value)} required />
        <TextField label="Contraseña" name="password" type="password" autoComplete="new-password" minLength={8} value={password} onChange={(event) => setPassword(event.target.value)} hint="Mínimo 8 caracteres." required />
        {error ? <p role="alert" className="text-sm text-swissred">{error}</p> : null}
        <Button type="submit" className="w-full" disabled={busy}>
          {busy ? "Creando cuenta…" : "Crear cuenta"} <ArrowRight size={16} strokeWidth={1.5} />
        </Button>
      </form>
      <div className="flex items-center gap-4 text-[10px] uppercase tracking-[0.18em] text-muted">
        <span className="h-px flex-1 bg-hairline" /><span>O utiliza</span><span className="h-px flex-1 bg-hairline" />
      </div>
      <OAuthButtons />
      <p className="text-sm text-muted">
        ¿Ya tienes cuenta?{" "}
        <Link to={withWindowContext("/login")} className="font-semibold text-carbon underline decoration-swissred decoration-2 underline-offset-4">Inicia sesión</Link>
      </p>
    </div>
  );
}
