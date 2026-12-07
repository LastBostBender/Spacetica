import { useEffect, useState, type PropsWithChildren } from "react";
import { ExternalLink, Smartphone } from "lucide-react";

const DESKTOP_QUERY = "(min-width: 720px) and (pointer: fine)";

export function PortraitViewport({ children }: PropsWithChildren) {
  const [isDesktop, setIsDesktop] = useState(
    () => typeof window !== "undefined" && window.matchMedia(DESKTOP_QUERY).matches,
  );
  const [isPopup] = useState(
    () => typeof window !== "undefined" &&
      window.matchMedia(DESKTOP_QUERY).matches &&
      new URLSearchParams(window.location.search).get("spaceticaWindow") === "1",
  );
  const [launchMessage, setLaunchMessage] = useState("");

  useEffect(() => {
    const media = window.matchMedia(DESKTOP_QUERY);
    const update = () => setIsDesktop(media.matches);
    update();
    media.addEventListener("change", update);
    return () => media.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    if (isPopup) {
      if (window.opener) window.opener = null;
      window.focus();
      document.title = "Spacetica — Ventana de juego";
    }
  }, [isPopup]);

  function openGameWindow() {
    const targetUrl = new URL(window.location.href);
    targetUrl.searchParams.set("spaceticaWindow", "1");

    const width = Math.min(480, window.screen.availWidth - 40);
    const height = Math.min(1050, window.screen.availHeight - 40);
    const left = Math.max(0, Math.round((window.screen.availWidth - width) / 2));
    const top = Math.max(0, Math.round((window.screen.availHeight - height) / 2));
    const features = [
      "popup=yes",
      `width=${width}`,
      `height=${height}`,
      `left=${left}`,
      `top=${top}`,
      "resizable=yes",
      "scrollbars=no",
      "menubar=no",
      "toolbar=no",
    ].join(",");

    const gameWindow = window.open(targetUrl.toString(), "spacetica-game", features);

    if (!gameWindow) {
      setLaunchMessage("El navegador bloqueó la ventana. Permite ventanas emergentes para este sitio y vuelve a intentarlo.");
      return;
    }

    gameWindow.opener = null;
    gameWindow.focus();
    setLaunchMessage("Ventana de juego abierta. Esta pestaña permanece como punto de acceso.");
  }

  return (
    <div
      className="game-host"
      data-desktop={isDesktop ? "true" : "false"}
      data-popup={isPopup ? "true" : "false"}
    >
      {isDesktop && !isPopup ? (
        <main className="game-launcher">
          <div className="game-launcher__brand">
            <Smartphone size={18} strokeWidth={1.6} />
            <span>SPACETICA</span>
            <span className="game-launcher__separator">/</span>
            <span className="game-launcher__mode">ENTORNO DE ESCRITORIO</span>
          </div>

          <div className="game-launcher__content">
            <p className="game-launcher__eyebrow">Interfaz de juego / 9:19.5</p>
            <h1>Abre tu ventana de juego.</h1>
            <p>
              Spacetica se ejecuta en una ventana independiente y conserva el formato
              vertical de móvil. Esta pestaña permanece como punto de acceso.
            </p>
          </div>

          <button type="button" className="game-launcher__button" onClick={openGameWindow}>
            Abrir ventana de juego
            <ExternalLink size={16} strokeWidth={1.7} />
          </button>

          {launchMessage ? (
            <p className="game-launcher__message" role="status">{launchMessage}</p>
          ) : null}

          <p className="game-launcher__footer">Ventana independiente · Formato vertical</p>
        </main>
      ) : (
        <section className="portrait-device" aria-label="Spacetica, interfaz vertical">
          <div className="portrait-device__screen">{children}</div>
        </section>
      )}
    </div>
  );
}
