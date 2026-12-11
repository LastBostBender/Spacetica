import { useEffect, useRef, useState, type ChangeEvent, type FormEvent } from "react";
import type { User } from "@supabase/supabase-js";
import { Camera, KeyRound, X, UserRound } from "lucide-react";
import { supabase } from "../../lib/supabase";

const AVATAR_BUCKET = "captain-avatars";
const MAX_AVATAR_BYTES = 80 * 1024;
const IMAGE_EXTENSIONS: Record<string, string> = {
  "image/jpeg": "jpg",
  "image/png": "png",
  "image/webp": "webp",
  "image/avif": "avif",
};

type EditProfileDialogProps = {
  user: User;
  open: boolean;
  onClose: () => void;
};

function profileErrorMessage(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  if (/invalid.*current.*password|current.*password.*invalid|incorrect.*password/i.test(message)) {
    return "La contraseña actual no es correcta.";
  }
  if (/password.*(length|characters)|weak password/i.test(message)) {
    return "La nueva contraseña no cumple los requisitos de seguridad.";
  }
  return "No se pudo guardar el cambio. Revisa los datos e inténtalo de nuevo.";
}

export function EditProfileDialog({ user, open, onClose }: EditProfileDialogProps) {
  const avatarInputRef = useRef<HTMLInputElement>(null);
  const [username, setUsername] = useState("");
  const [avatarUrl, setAvatarUrl] = useState<string | null>(null);
  const [avatarPath, setAvatarPath] = useState<string | null>(null);
  const [avatarFile, setAvatarFile] = useState<File | null>(null);
  const [avatarPreview, setAvatarPreview] = useState<string | null>(null);
  const [profileBusy, setProfileBusy] = useState(false);
  const [profileError, setProfileError] = useState<string | null>(null);
  const [profileNotice, setProfileNotice] = useState<string | null>(null);
  const [currentPassword, setCurrentPassword] = useState("");
  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [passwordBusy, setPasswordBusy] = useState(false);
  const [passwordError, setPasswordError] = useState<string | null>(null);
  const [passwordNotice, setPasswordNotice] = useState<string | null>(null);

  useEffect(() => {
    if (!open) return;
    const metadata = user.user_metadata ?? {};
    const savedUsername = typeof metadata.username === "string" ? metadata.username : "";
    const savedAvatarUrl = typeof metadata.avatar_url === "string" ? metadata.avatar_url : null;
    const savedAvatarPath = typeof metadata.avatar_path === "string" ? metadata.avatar_path : null;
    setUsername(savedUsername);
    setAvatarUrl(savedAvatarUrl);
    setAvatarPath(savedAvatarPath);
    setAvatarPreview(savedAvatarUrl);
    setAvatarFile(null);
    setProfileBusy(false);
    setProfileError(null);
    setProfileNotice(null);
    setCurrentPassword("");
    setNewPassword("");
    setConfirmPassword("");
    setPasswordBusy(false);
    setPasswordError(null);
    setPasswordNotice(null);
  }, [open, user.id]);

  useEffect(() => {
    if (!open) return;
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !profileBusy && !passwordBusy) onClose();
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [open, profileBusy, passwordBusy, onClose]);

  useEffect(() => {
    return () => {
      if (avatarPreview?.startsWith("blob:")) URL.revokeObjectURL(avatarPreview);
    };
  }, [avatarPreview]);

  function handleAvatarChange(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0] ?? null;
    event.target.value = "";
    if (!file) return;

    if (file.size > MAX_AVATAR_BYTES) {
      setProfileError("La imagen supera el límite de 80 KB.");
      return;
    }
    if (!Object.prototype.hasOwnProperty.call(IMAGE_EXTENSIONS, file.type)) {
      setProfileError("Usa una imagen JPG, PNG, WebP o AVIF.");
      return;
    }

    setAvatarFile(file);
    setAvatarPreview(URL.createObjectURL(file));
    setProfileError(null);
    setProfileNotice(null);
  }

  async function handleProfileSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const cleanUsername = username.trim();
    if (!/^[A-Za-z0-9_]{3,24}$/.test(cleanUsername)) {
      setProfileError("El nombre debe tener entre 3 y 24 letras, números o guiones bajos.");
      return;
    }
    if (avatarFile && avatarFile.size > MAX_AVATAR_BYTES) {
      setProfileError("La imagen supera el límite de 80 KB.");
      return;
    }

    setProfileBusy(true);
    setProfileError(null);
    setProfileNotice(null);

    const previousPath = avatarPath;
    let uploadedPath: string | null = null;

    try {
      const metadata: Record<string, unknown> = {
        ...(user.user_metadata ?? {}),
        username: cleanUsername,
      };

      if (avatarFile) {
        const extension = IMAGE_EXTENSIONS[avatarFile.type];
        const nextPath = `${user.id}/avatar.${extension}`;
        const { error: uploadError } = await supabase.storage
          .from(AVATAR_BUCKET)
          .upload(nextPath, avatarFile, {
            cacheControl: "0",
            contentType: avatarFile.type,
            upsert: true,
          });
        if (uploadError) throw uploadError;

        uploadedPath = nextPath;
        const { data: publicData } = supabase.storage.from(AVATAR_BUCKET).getPublicUrl(nextPath);
        const nextUrl = `${publicData.publicUrl}?v=${Date.now()}`;
        metadata.avatar_path = nextPath;
        metadata.avatar_url = nextUrl;
      }

      const { error: updateError } = await supabase.auth.updateUser({ data: metadata });
      if (updateError) {
        if (uploadedPath && uploadedPath !== previousPath) {
          await supabase.storage.from(AVATAR_BUCKET).remove([uploadedPath]);
        }
        throw updateError;
      }

      const nextAvatarUrl = typeof metadata.avatar_url === "string" ? metadata.avatar_url : avatarUrl;
      const nextAvatarPath = typeof metadata.avatar_path === "string" ? metadata.avatar_path : avatarPath;
      if (avatarFile && previousPath && previousPath !== nextAvatarPath) {
        await supabase.storage.from(AVATAR_BUCKET).remove([previousPath]);
      }

      setUsername(cleanUsername);
      setAvatarUrl(nextAvatarUrl);
      setAvatarPath(nextAvatarPath);
      setAvatarPreview(nextAvatarUrl);
      setAvatarFile(null);
      setProfileNotice("Perfil actualizado.");
    } catch (error) {
      setProfileError(profileErrorMessage(error));
    } finally {
      setProfileBusy(false);
    }
  }

  async function handlePasswordSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!currentPassword) {
      setPasswordError("Introduce tu contraseña actual.");
      return;
    }
    if (newPassword.length < 8) {
      setPasswordError("La nueva contraseña debe tener al menos 8 caracteres.");
      return;
    }
    if (newPassword !== confirmPassword) {
      setPasswordError("Las contraseñas nuevas no coinciden.");
      return;
    }
    if (newPassword === currentPassword) {
      setPasswordError("La nueva contraseña debe ser diferente de la actual.");
      return;
    }

    setPasswordBusy(true);
    setPasswordError(null);
    setPasswordNotice(null);
    try {
      const { error } = await supabase.auth.updateUser({
        current_password: currentPassword,
        password: newPassword,
      });
      if (error) throw error;

      setCurrentPassword("");
      setNewPassword("");
      setConfirmPassword("");
      setPasswordNotice("Contraseña actualizada.");
    } catch (error) {
      setPasswordError(profileErrorMessage(error));
    } finally {
      setPasswordBusy(false);
    }
  }

  if (!open) return null;

  return (
    <div
      className="profile-dialog__backdrop"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget && !profileBusy && !passwordBusy) onClose();
      }}
    >
      <section className="profile-dialog" role="dialog" aria-modal="true" aria-labelledby="profile-dialog-title">
        <header className="profile-dialog__header">
          <div>
            <p className="profile-dialog__eyebrow">Identidad de a bordo</p>
            <h2 id="profile-dialog-title">Editar perfil</h2>
          </div>
          <button
            type="button"
            className="profile-dialog__close"
            aria-label="Cerrar"
            onClick={onClose}
            disabled={profileBusy || passwordBusy}
          >
            <X size={17} />
          </button>
        </header>

        <form className="profile-dialog__form" onSubmit={handleProfileSubmit}>
          <div className="profile-dialog__avatar-row">
            <div className="profile-dialog__avatar">
              {avatarPreview ? (
                <img src={avatarPreview} alt="Imagen de perfil" />
              ) : (
                <UserRound size={27} strokeWidth={1.4} aria-hidden="true" />
              )}
            </div>
            <div className="profile-dialog__avatar-actions">
              <button type="button" className="profile-dialog__secondary" onClick={() => avatarInputRef.current?.click()}>
                <Camera size={14} /> Añadir imagen
              </button>
              <span>JPG, PNG, WebP o AVIF · máximo 80 KB</span>
              <input
                ref={avatarInputRef}
                className="profile-dialog__file"
                type="file"
                accept="image/jpeg,image/png,image/webp,image/avif"
                onChange={handleAvatarChange}
              />
            </div>
          </div>

          <label className="profile-dialog__label" htmlFor="profile-captain-name">Nombre de capitán</label>
          <input
            id="profile-captain-name"
            className="profile-dialog__input"
            type="text"
            autoComplete="username"
            minLength={3}
            maxLength={24}
            pattern="[A-Za-z0-9_]{3,24}"
            value={username}
            onChange={(event) => setUsername(event.target.value)}
            required
          />
          <p className="profile-dialog__hint">Entre 3 y 24 caracteres: letras, números y guion bajo.</p>

          {profileError ? <p className="profile-dialog__error" role="alert">{profileError}</p> : null}
          {profileNotice ? <p className="profile-dialog__notice" role="status">{profileNotice}</p> : null}
          <button type="submit" className="profile-dialog__primary" disabled={profileBusy}>
            {profileBusy ? "Guardando…" : "Guardar perfil"}
          </button>
        </form>

        <div className="profile-dialog__divider" />

        <form className="profile-dialog__form" onSubmit={handlePasswordSubmit}>
          <div className="profile-dialog__section-title">
            <KeyRound size={15} />
            <h3>Cambiar contraseña</h3>
          </div>

          <label className="profile-dialog__label" htmlFor="profile-current-password">Contraseña actual</label>
          <input
            id="profile-current-password"
            className="profile-dialog__input"
            type="password"
            autoComplete="current-password"
            value={currentPassword}
            onChange={(event) => setCurrentPassword(event.target.value)}
            required
          />

          <label className="profile-dialog__label" htmlFor="profile-new-password">Nueva contraseña</label>
          <input
            id="profile-new-password"
            className="profile-dialog__input"
            type="password"
            autoComplete="new-password"
            minLength={8}
            value={newPassword}
            onChange={(event) => setNewPassword(event.target.value)}
            required
          />

          <label className="profile-dialog__label" htmlFor="profile-confirm-password">Repetir nueva contraseña</label>
          <input
            id="profile-confirm-password"
            className="profile-dialog__input"
            type="password"
            autoComplete="new-password"
            minLength={8}
            value={confirmPassword}
            onChange={(event) => setConfirmPassword(event.target.value)}
            required
          />

          {passwordError ? <p className="profile-dialog__error" role="alert">{passwordError}</p> : null}
          {passwordNotice ? <p className="profile-dialog__notice" role="status">{passwordNotice}</p> : null}
          <button type="submit" className="profile-dialog__secondary profile-dialog__password-submit" disabled={passwordBusy}>
            {passwordBusy ? "Actualizando…" : "Actualizar contraseña"}
          </button>
        </form>
      </section>
    </div>
  );
}
