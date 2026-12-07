import { useEffect, useState, type ComponentType, type SVGProps } from "react";
import {
  ArrowLeftRight,
  ClipboardList,
  FlaskConical,
  Fuel,
  Globe2,
  LogOut,
  Orbit,
  Shield,
  Ship as ShipIcon,
  Utensils,
  Users,
  Warehouse,
  Wrench,
  X,
  MapPin,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { useNavigate } from "react-router-dom";
import { useAuth } from "../hooks/useAuth";
import { useShip } from "../hooks/useShip";
import { supabase } from "../lib/supabase";
import { withWindowContext } from "../lib/navigation";

type SectionId = "carrier" | "hangar" | "workshop" | "crew" | "missions" | "research" | "ship";
type HangarView = "planetary" | "zones";

type NavigationItem = {
  id: SectionId;
  label: string;
  icon: LucideIcon;
};

const navigationItems: NavigationItem[] = [
  { id: "carrier", label: "Perfil de porta-nave", icon: Globe2 },
  { id: "hangar", label: "Hangar", icon: Warehouse },
  { id: "workshop", label: "Taller", icon: Wrench },
  { id: "crew", label: "Tripulación", icon: Users },
  { id: "missions", label: "Misiones", icon: ClipboardList },
  { id: "research", label: "Investigación", icon: FlaskConical },
  { id: "ship", label: "Perfil de nave", icon: ShipIcon },
];

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

function resourcePercentage(current: number, maximum: number): number {
  if (maximum <= 0) return 0;
  return Math.round((current / maximum) * 100);
}

function ResourceIndicator({
  icon: Icon,
  label,
  current,
  maximum,
}: {
  icon: LucideIcon;
  label: string;
  current: number;
  maximum: number;
}) {
  const percentage = resourcePercentage(current, maximum);

  return (
    <div
      className="port-resource"
      role="meter"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={percentage}
      title={`${label}: ${current} / ${maximum}`}
    >
      <Icon size={14} strokeWidth={1.8} aria-hidden="true" />
      <span>{percentage} %</span>
    </div>
  );
}

function SectionIntro({
  eyebrow,
  title,
  description,
}: {
  eyebrow: string;
  title: string;
  description: string;
}) {
  return (
    <section className="port-section-intro">
      <p className="port-eyebrow">{eyebrow}</p>
      <h1>{title}</h1>
      <p>{description}</p>
    </section>
  );
}

export function DashboardPage() {
  const { user } = useAuth();
  const { ship, system, loading, error } = useShip();
  const navigate = useNavigate();
  const [activeSection, setActiveSection] = useState<SectionId | null>("hangar");
  const [hangarView, setHangarView] = useState<HangarView>("planetary");

  useEffect(() => {
    if (!loading && !error && !ship) {
      navigate(withWindowContext("/create-ship"), { replace: true });
    }
  }, [loading, error, ship, navigate]);

  async function handleSignOut() {
    const { error: signOutError } = await supabase.auth.signOut();
    if (!signOutError) navigate(withWindowContext("/login"), { replace: true });
  }

  if (loading) {
    return <main className="port-state"><p>Localizando nave…</p></main>;
  }

  if (error) {
    return (
      <main className="port-state">
        <div className="port-state__message">
          <p className="port-eyebrow">Error de localización</p>
          <h1>No se pudo localizar tu nave.</h1>
          <p role="alert">{error}</p>
          <button type="button" onClick={() => window.location.reload()}>Reintentar</button>
        </div>
      </main>
    );
  }

  if (!ship) {
    return <main className="port-state"><p>Abriendo puerto…</p></main>;
  }

  if (!system) {
    return (
      <main className="port-state">
        <p role="alert">No se pudo resolver el sistema de la ubicación actual.</p>
      </main>
    );
  }

  const coordinate = [
    formatAxisCoordinate(system.x),
    formatAxisCoordinate(system.y),
    formatAxisCoordinate(system.z),
  ].join(", ");
  const isAtJumpPort = ship.planet_number === system.jump_port_planet;
  const activeItem = navigationItems.find((item) => item.id === activeSection);

  return (
    <main className="port-layout">
      <header className="port-head">
        <div className="port-head__brand" aria-label="Spacetica">SPT</div>
        <div className="port-head__resources" aria-label="Estado de recursos">
          <ResourceIndicator icon={Fuel} label="Combustible" current={ship.fuel} maximum={ship.max_fuel} />
          <ResourceIndicator icon={Utensils} label="Alimento" current={ship.food} maximum={ship.max_food} />
          <ResourceIndicator icon={Shield} label="Integridad del casco" current={ship.hull_integrity} maximum={ship.max_hull} />
        </div>
      </header>

      <div className="port-workspace">
        <aside className="port-sidebar" aria-label="Secciones del juego">
          <nav className="port-sidebar__navigation">
            {navigationItems.map((item) => {
              const Icon = item.icon;
              const selected = activeSection === item.id;

              return (
                <button
                  key={item.id}
                  type="button"
                  className={`port-sidebar__button${selected ? " is-active" : ""}`}
                  aria-label={item.label}
                  aria-pressed={selected}
                  title={item.label}
                  onClick={() => setActiveSection(item.id)}
                >
                  <Icon size={19} strokeWidth={1.7} />
                </button>
              );
            })}
          </nav>

          <div className="port-sidebar__footer">
            <button
              type="button"
              className="port-sidebar__button"
              aria-label="Cerrar sección"
              title="Cerrar sección"
              onClick={() => setActiveSection(null)}
            >
              <X size={19} strokeWidth={1.7} />
            </button>
            <button
              type="button"
              className="port-sidebar__button"
              aria-label="Cerrar sesión"
              title={user?.email ? `Cerrar sesión: ${user.email}` : "Cerrar sesión"}
              onClick={handleSignOut}
            >
              <LogOut size={18} strokeWidth={1.7} />
            </button>
          </div>
        </aside>

        {activeSection === "hangar" ? (
          <nav className="port-subnav" aria-label="Vistas del hangar">
            <button
              type="button"
              className={`port-subnav__button${hangarView === "planetary" ? " is-active" : ""}`}
              aria-pressed={hangarView === "planetary"}
              onClick={() => setHangarView("planetary")}
              title="Viaje de planeta a planeta"
            >
              <ArrowLeftRight size={19} strokeWidth={1.7} />
              <span>Planeta a planeta</span>
            </button>
            <button
              type="button"
              className={`port-subnav__button${hangarView === "zones" ? " is-active" : ""}`}
              aria-pressed={hangarView === "zones"}
              onClick={() => setHangarView("zones")}
              title="Desplazamiento por zonas interplanetarias"
            >
              <Orbit size={19} strokeWidth={1.7} />
              <span>Zonas interplanetarias</span>
            </button>
          </nav>
        ) : null}

        <section className="port-main" aria-live="polite">
          {!activeSection ? (
            <div className="port-overview">
              <p className="port-eyebrow">Puerto / Ubicación actual</p>
              <h1>{system.name}</h1>
              <p className="port-coordinate">[{coordinate}]</p>
              <div className="port-location-card">
                <MapPin size={17} />
                <div>
                  <strong>Planeta {ship.planet_number}</strong>
                  <span>{isAtJumpPort ? "Puerto de salto" : "Ubicación planetaria"}</span>
                </div>
              </div>
            </div>
          ) : null}

          {activeSection === "carrier" ? (
            <SectionIntro
              eyebrow="Transporte entre sistemas"
              title="Perfil de porta-nave"
              description="El porta-nave permitirá realizar saltos entre sistemas solares y conectar las coordenadas del universo. Su funcionamiento y sus operaciones se definirán en una etapa posterior."
            />
          ) : null}

          {activeSection === "hangar" ? (
            <div className="port-hangar-view">
              <div className="port-location-heading">
                <p className="port-eyebrow">Hangar / Ubicación actual</p>
                <h1>{system.name}</h1>
                <p className="port-coordinate">[{coordinate}]</p>
                <div className="port-location-card">
                  <MapPin size={17} />
                  <div>
                    <strong>Planeta {ship.planet_number}</strong>
                    <span>{isAtJumpPort ? "Puerto de salto" : "Ubicación planetaria"}</span>
                  </div>
                </div>
              </div>

              <div className="port-view-panel">
                <p className="port-eyebrow">Vista del hangar</p>
                {hangarView === "planetary" ? (
                  <>
                    <h2>Viaje planeta a planeta</h2>
                    <p>Esta vista corresponderá al tránsito orbital entre los planetas del sistema solar actual.</p>
                  </>
                ) : (
                  <>
                    <h2>Zonas interplanetarias</h2>
                    <p>Esta vista corresponderá al espacio local que rodea los planetas y a sus zonas de referencia.</p>
                  </>
                )}
                <span className="port-module-status">Vista seleccionada · Navegación aún no habilitada</span>
              </div>
            </div>
          ) : null}

          {activeSection === "workshop" ? (
            <SectionIntro
              eyebrow="Servicios planetarios"
              title="Taller"
              description="Aquí se gestionarán las reparaciones y mejoras de la nave. La disponibilidad dependerá de las instalaciones asignadas al planeta."
            />
          ) : null}

          {activeSection === "crew" ? (
            <SectionIntro
              eyebrow="Personal de a bordo"
              title="Tripulación"
              description="Esta sección reunirá la información y la gestión de los tripulantes que acompañan al comandante."
            />
          ) : null}

          {activeSection === "missions" ? (
            <SectionIntro
              eyebrow="Tablón del puerto"
              title="Misiones"
              description="Aquí se publicarán los encargos disponibles y el seguimiento de las misiones aceptadas. El primer ciclo será aceptar, transportar y entregar bienes."
            />
          ) : null}

          {activeSection === "research" ? (
            <SectionIntro
              eyebrow="Desarrollo tecnológico"
              title="Investigación"
              description="Esta sección reunirá los proyectos de investigación y el progreso tecnológico de la nave."
            />
          ) : null}

          {activeSection === "ship" ? (
            <div className="port-ship-profile">
              <SectionIntro
                eyebrow="Registro de nave"
                title={ship.name}
                description="Perfil y capacidades actuales de tu nave."
              />
              <div className="port-profile-grid">
                <div><span>Clase</span><strong>{ship.class}</strong></div>
                <div><span>Integridad</span><strong>{ship.hull_integrity} / {ship.max_hull}</strong></div>
                <div><span>Combustible</span><strong>{ship.fuel} / {ship.max_fuel}</strong></div>
                <div><span>Alimento</span><strong>{ship.food} / {ship.max_food}</strong></div>
                <div><span>Créditos</span><strong>{ship.credits.toLocaleString("es-ES")}</strong></div>
                <div><span>Ubicación</span><strong>[{coordinate}] · P{ship.planet_number}</strong></div>
              </div>
            </div>
          ) : null}
        </section>
      </div>
    </main>
  );
}
