import type { ButtonHTMLAttributes, InputHTMLAttributes, PropsWithChildren } from "react";

type ButtonProps = ButtonHTMLAttributes<HTMLButtonElement> & { variant?: "primary" | "secondary" };

export function Button({ variant = "primary", className = "", type = "button", ...props }: ButtonProps) {
  const base = "inline-flex min-h-12 items-center justify-center gap-3 border-2 px-5 py-3 text-xs font-semibold uppercase tracking-[0.14em] transition-colors disabled:cursor-not-allowed disabled:opacity-45";
  const variantClass = variant === "primary"
    ? "border-carbon bg-carbon text-cream hover:border-swissred hover:bg-swissred"
    : "border-carbon bg-transparent text-carbon hover:bg-carbon hover:text-cream";
  return <button type={type} className={`${base} ${variantClass} ${className}`} {...props} />;
}

type TextFieldProps = InputHTMLAttributes<HTMLInputElement> & {
  label: string;
  error?: string;
  hint?: string;
};

export function TextField({ label, id, error, hint, className = "", ...props }: TextFieldProps) {
  const inputId = id ?? props.name;
  return (
    <div className="space-y-2">
      <label htmlFor={inputId} className="block text-xs font-semibold uppercase tracking-[0.14em]">{label}</label>
      <input
        id={inputId}
        className={`w-full border-0 border-b-2 border-carbon bg-transparent px-0 py-3 text-base outline-none placeholder:text-muted/60 focus:border-swissred disabled:opacity-50 ${className}`}
        aria-invalid={Boolean(error)}
        aria-describedby={error ? `${inputId}-error` : hint ? `${inputId}-hint` : undefined}
        {...props}
      />
      {error ? <p id={`${inputId}-error`} className="text-xs text-swissred">{error}</p> : null}
      {!error && hint ? <p id={`${inputId}-hint`} className="text-xs text-muted">{hint}</p> : null}
    </div>
  );
}

export function Panel({ children, className = "" }: PropsWithChildren<{ className?: string }>) {
  return <section className={`border-2 border-carbon bg-cream p-5 md:p-7 ${className}`}>{children}</section>;
}
