import { useEffect } from "react";
import {
  Check,
  Moon,
  Satellite,
  Sun,
  X,
} from "lucide-react";
import type {
  NotificationPreferences,
  ProbeNotificationReason,
} from "../../lib/notificationPreferences";

type AppearanceTheme = "dark" | "light";

type SettingsDialogProps = {
  open: boolean;
  theme: AppearanceTheme;
  preferences: NotificationPreferences;
  onThemeChange: (theme: AppearanceTheme) => void;
  onPreferencesChange: (preferences: NotificationPreferences) => void;
  onClose: () => void;
};

const probeReasons: Array<{ key: ProbeNotificationReason; label: string; detail: string }> = [
  { key: "capacity_full", label: "Capacidad de carga completa", detail: "La sonda ha agotado el espacio de almacenamiento." },
  { key: "life_exhausted", label: "Vida útil agotada", detail: "La sonda ya no puede continuar operando." },
  { key: "planned_cycles_complete", label: "Ciclos programados completados", detail: "La sonda terminó el ciclo de despliegue previsto." },
  { key: "other", label: "Otro motivo", detail: "Avisos de sonda sin una causa clasificada." },
];

function SwitchControl({
  checked,
  label,
  disabled = false,
  onChange,
}: {
  checked: boolean;
  label: string;
  disabled?: boolean;
  onChange: (checked: boolean) => void;
}) {
  return (
    <button
      type="button"
      className={"settings-dialog__switch" + (checked ? " is-on" : "")}
      role="switch"
      aria-label={label}
      aria-checked={checked}
      disabled={disabled}
      onClick={() => onChange(!checked)}
    >
      <span />
    </button>
  );
}

export function SettingsDialog({
  open,
  theme,
  preferences,
  onThemeChange,
  onPreferencesChange,
  onClose,
}: SettingsDialogProps) {
  useEffect(() => {
    if (!open) return;
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  function updateProbeMaster(enabled: boolean) {
    onPreferencesChange({
      ...preferences,
      probes: { ...preferences.probes, enabled },
    });
  }

  function updateProbeReason(reason: ProbeNotificationReason, enabled: boolean) {
    onPreferencesChange({
      ...preferences,
      probes: {
        ...preferences.probes,
        reasons: { ...preferences.probes.reasons, [reason]: enabled },
      },
    });
  }

  return (
    <div
      className="settings-dialog__backdrop"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <section
        id="settings-dialog"
        className="settings-dialog"
        role="dialog"
        aria-modal="true"
        aria-labelledby="settings-dialog-title"
      >
        <header className="settings-dialog__header">
          <div>
            <p className="settings-dialog__eyebrow">Configuración de a bordo</p>
            <h2 id="settings-dialog-title">Ajustes</h2>
          </div>
          <button type="button" className="settings-dialog__close" aria-label="Cerrar ajustes" onClick={onClose}>
            <X size={17} />
          </button>
        </header>

        <section className="settings-dialog__section" aria-labelledby="settings-appearance-title">
          <div className="settings-dialog__section-title">
            <h3 id="settings-appearance-title">Apariencia</h3>
          </div>
          <div className="settings-dialog__theme-options" role="radiogroup" aria-label="Tema de color">
            <button
              type="button"
              className={"settings-dialog__theme-option" + (theme === "dark" ? " is-selected" : "")}
              role="radio"
              aria-checked={theme === "dark"}
              onClick={() => onThemeChange("dark")}
            >
              <Moon size={17} />
              <span>Oscuro</span>
              {theme === "dark" ? <Check size={14} /> : null}
            </button>
            <button
              type="button"
              className={"settings-dialog__theme-option" + (theme === "light" ? " is-selected" : "")}
              role="radio"
              aria-checked={theme === "light"}
              onClick={() => onThemeChange("light")}
            >
              <Sun size={17} />
              <span>Claro</span>
              {theme === "light" ? <Check size={14} /> : null}
            </button>
          </div>
        </section>

        <section className="settings-dialog__section" aria-labelledby="settings-probes-title">
          <div className="settings-dialog__group-header">
            <div className="settings-dialog__section-title">
              <Satellite size={16} />
              <h3 id="settings-probes-title">Notificaciones de sonda</h3>
            </div>
            <SwitchControl
              checked={preferences.probes.enabled}
              label="Activar todas las notificaciones de sonda"
              onChange={updateProbeMaster}
            />
          </div>
          <div className={"settings-dialog__options" + (!preferences.probes.enabled ? " is-disabled" : "")}>
            {probeReasons.map((reason) => (
              <div className="settings-dialog__option" key={reason.key}>
                <div className="settings-dialog__option-copy">
                  <strong>{reason.label}</strong>
                  <small>{reason.detail}</small>
                </div>
                <SwitchControl
                  checked={preferences.probes.reasons[reason.key]}
                  label={reason.label}
                  disabled={!preferences.probes.enabled}
                  onChange={(enabled) => updateProbeReason(reason.key, enabled)}
                />
              </div>
            ))}
          </div>
        </section>

      </section>
    </div>
  );
}
