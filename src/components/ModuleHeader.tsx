import type { LucideIcon } from "lucide-react";
import { Earth, Galaxy } from "lucide-react";

type ModuleHeaderProps = {
  title: string;
  titleIcon: LucideIcon;
  planetName?: string;
  systemCoordinate?: string;
  showContext?: boolean;
  actionIcon?: LucideIcon;
  actionLabel?: string;
  actionTitle?: string;
  actionDisabled?: boolean;
  actionPressed?: boolean;
  onAction?: () => void;
};

export function ModuleHeader({
  title,
  titleIcon: TitleIcon,
  planetName,
  systemCoordinate,
  showContext = true,
  actionIcon: ActionIcon,
  actionLabel,
  actionTitle,
  actionDisabled = false,
  actionPressed,
  onAction,
}: ModuleHeaderProps) {
  return (
    <header className={`module-header${showContext ? "" : " module-header--single-line"}`}>
      <div className="module-header__copy">
        <div className="module-header__title">
          <TitleIcon size={16} strokeWidth={1.8} aria-hidden="true" />
          <strong>{title}</strong>
        </div>
        {showContext && systemCoordinate ? (
          <div className="module-header__context">
            <span className="module-header__planet">
              <Earth size={12} aria-hidden="true" />
              <span title={planetName}>{planetName}</span>
            </span>
            <span className="module-header__divider" aria-hidden="true">|</span>
            <span className="module-header__coordinate">
              <Galaxy size={12} aria-hidden="true" />
              <span>[{systemCoordinate}]</span>
            </span>
          </div>
        ) : null}
      </div>
      {ActionIcon && onAction ? (
        <button
          type="button"
          className="hangar-header__toggle"
          aria-label={actionLabel ?? "Cambiar vista"}
          title={actionTitle ?? actionLabel ?? "Cambiar vista"}
          aria-pressed={actionPressed}
          disabled={actionDisabled}
          onClick={onAction}
        >
          <ActionIcon size={16} strokeWidth={1.8} aria-hidden="true" />
        </button>
      ) : null}
    </header>
  );
}
