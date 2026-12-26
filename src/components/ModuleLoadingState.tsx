import { LoaderCircle } from "lucide-react";

type ModuleLoadingStateProps = {
  message: string;
};

/**
 * Shared initial-loading state for module content.
 * Keep it out of refresh paths so already-rendered data remains visible.
 */
export function ModuleLoadingState({ message }: ModuleLoadingStateProps) {
  return (
    <div className="module-loading-state" role="status" aria-live="polite">
      <LoaderCircle className="module-loading-state__icon" size={17} strokeWidth={1.8} aria-hidden="true" />
      <span>{message}</span>
    </div>
  );
}
