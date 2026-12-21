import { useEffect } from "react";
import {
  Check,
  Droplets,
  Fuel,
  Moon,
  Satellite,
  Sun,
  Utensils,
  X,
} from "lucide-react";
import type {
  NotificationPreferences,
  ProbeNotificationReason,
  SupplyResource,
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

const supplyResources: Array<{ key: SupplyResource; label: string; icon: typeof Fuel }> = [
  { key: "fuel", label: "Combustible", icon: Fuel },
  { key: "food", label: "Alimentos", icon: Utensils },
  { key: "water", label: "Agua", icon: Droplets },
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

  function updateSupplyMaster(enabled: boolean) {
    onPreferencesChange({
      ...preferences,
      supplies: { ...preferences.supplies, enabled },
    });
  }

  function updateSupplyEnabled(resource: SupplyResource, enabled: boolean) {
    onPreferencesChange({
      ...preferences,
      supplies: {
        ...preferences.supplies,
        resources: {
          ...preferences.supplies.resources,
          [resource]: { ...preferences.supplies.resources[resource], enabled },
        },
      },
    });
  }

  function updateSupplyThreshold(resource: SupplyResource, threshold: number) {
    onPreferencesChange({
      ...preferences,
      supplies: {
        ...preferences.supplies,
        resources: {
          ...preferences.supplies.resources,
          [resource]: {
            ...preferences.supplies.resources[resource],
            threshold: Math.min(45, Math.max(10, threshold)),
          },
        },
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

        <section className="settings-dialog__section" aria-labelledby="settings-supplies-title">
          <div className="settings-dialog__group-header">
            <div className="settings-dialog__section-title">
              <Fuel size={16} />
              <h3 id="settings-supplies-title">Notificaciones de consumibles</h3>
            </div>
            <SwitchControl
              checked={preferences.supplies.enabled}
              label="Activar todas las notificaciones de consumibles"
              onChange={updateSupplyMaster}
            />
          </div>
          <div className={"settings-dialog__options" + (!preferences.supplies.enabled ? " is-disabled" : "")}>
            {supplyResources.map((resource) => {
              const Icon = resource.icon;
              const preference = preferences.supplies.resources[resource.key];
              const enabled = preferences.supplies.enabled && preference.enabled;
              return (
                <div className="settings-dialog__supply-option" key={resource.key}>
                  <div className="settings-dialog__option">
                    <div className="settings-dialog__option-copy settings-dialog__option-copy--resource">
                      <Icon size={14} />
                      <strong>{resource.label}</strong>
                    </div>
                    <SwitchControl
                      checked={preference.enabled}
                      label={`Aviso de ${resource.label.toLowerCase()}`}
                      disabled={!preferences.supplies.enabled}
                      onChange={(value) => updateSupplyEnabled(resource.key, value)}
                    />
                  </div>
                  {enabled ? (
                    <div className="settings-dialog__threshold">
                      <div className="settings-dialog__threshold-heading">
                        <span>Avisar cuando quede</span>
                        <strong>{preference.threshold} %</strong>
                      </div>
                      <input
                        type="range"
                        min={10}
                        max={45}
                        step={1}
                        value={preference.threshold}
                        aria-label={`Umbral de aviso de ${resource.label.toLowerCase()}`}
                        onChange={(event) => updateSupplyThreshold(resource.key, Number(event.target.value))}
                      />
                      <div className="settings-dialog__threshold-limits">
                        <span>10 %</span>
                        <span>45 %</span>
                      </div>
                    </div>
                  ) : null}
                </div>
              );
            })}
          </div>
        </section>
      </section>
    </div>
  );
}
