import { Link } from "react-router-dom";
import { Orbit } from "lucide-react";
import { LoginForm, RegisterForm } from "../components/auth/AuthForms";
import { Panel } from "../components/ui";

function AuthLayout({ mode }: { mode: "login" | "register" }) {
  const isLogin = mode === "login";
  return (
    <main className="page-grid min-h-screen bg-cream">
      <div className="mx-auto grid min-h-screen w-full max-w-7xl grid-cols-1 md:grid-cols-12">
        <aside className="hidden border-r border-hairline p-8 md:col-span-5 md:flex md:flex-col md:justify-between">
          <Link to="/" className="flex items-center gap-3 text-sm font-bold uppercase tracking-[0.2em]"><Orbit size={19} strokeWidth={1.5} /> Spacetica</Link>
          <div className="max-w-sm">
            <p className="mb-5 text-[10px] font-semibold uppercase tracking-[0.22em] text-swissred">
              {isLogin ? "Frontera / 001" : "Nueva expedición / 001"}
            </p>
            <h1 className="text-6xl font-semibold leading-[0.92] tracking-swiss">
              {isLogin ? "El espacio no espera." : "Tu historia empieza aquí."}
            </h1>
            <p className="mt-7 max-w-xs text-sm leading-6 text-muted">
              {isLogin ? "Una nave. Una tripulación por reunir. Una frontera por descubrir." : "Registra tu identidad y prepara el lanzamiento de tu primera fragata."}
            </p>
          </div>
          <p className="font-mono text-[10px] uppercase tracking-[0.16em] text-muted">Sistema de acceso / v0.1</p>
        </aside>
        <section className="flex items-center justify-center px-6 py-12 md:col-span-7 md:px-12">
          <div className="w-full max-w-md space-y-8">
            <div className="flex items-center gap-3 md:hidden"><Orbit size={19} strokeWidth={1.5} /><span className="text-sm font-bold uppercase tracking-[0.2em]">Spacetica</span></div>
            <div>
              <p className="mb-3 text-[10px] font-semibold uppercase tracking-[0.2em] text-swissred">{isLogin ? "Identificación del comandante" : "Alta de comandante"}</p>
              <h2 className="text-4xl font-semibold tracking-swiss">{isLogin ? "Bienvenido de vuelta." : "Crear cuenta."}</h2>
              <p className="mt-3 text-sm text-muted">{isLogin ? "Accede para continuar tu expedición." : "Elige tu identificador y registra tu acceso."}</p>
            </div>
            <Panel>{isLogin ? <LoginForm /> : <RegisterForm />}</Panel>
            <p className="text-[10px] uppercase tracking-[0.14em] text-muted">Spacetica · Exploración persistente</p>
          </div>
        </section>
      </div>
    </main>
  );
}

export function LoginPage() { return <AuthLayout mode="login" />; }
export function RegisterPage() { return <AuthLayout mode="register" />; }
