import { useEffect, useState, type PropsWithChildren } from "react";
import { ExternalLink, Smartphone } from "lucide-react";

const DESKTOP_QUERY = "(min-width: 720px) and (pointer: fine)";

export function PortraitViewport({ children }: PropsWithChildren) {
  const [isDesktop, setIsDesktop] = useState(
    () => typeof window !== "undefined" && window.matchMedia(DESKTOP_QUERY).matches,
  );
  const [isPopup] = useState(
    () => typeof window !== "undefined" &&
      new URLSearchParams(window.location.search).get("spaceticaWindow") === "1",
  );
  const [launchMessage, setLaunchMessage] = useState("");
  const isDesktopPopup = isDesktop && isPopup;

  useEffect(() => {
    const visualViewport = window.visualViewport;
    const syncAvailableViewport = () => {
      const availableHeight = visualViewport?.height || window.innerHeight;
      document.documentElement.style.setProperty(
        "--spacetica-visual-viewport-height",
        `${Math.ceil(availableHeight)}px`,
      );
    };

    syncAvailableViewport();
    window.addEventListener("resize", syncAvailableViewport);
    visualViewport?.addEventListener("resize", syncAvailableViewport);
    visualViewport?.addEventListener("scroll", syncAvailableViewport);

    return () => {
      window.removeEventListener("resize", syncAvailableViewport);
      visualViewport?.removeEventListener("resize", syncAvailableViewport);
      visualViewport?.removeEventListener("scroll", syncAvailableViewport);
      document.documentElement.style.removeProperty("--spacetica-visual-viewport-height");
    };
  }, []);

  useEffect(() => {
    const media = window.matchMedia(DESKTOP_QUERY);
    const update = () => setIsDesktop(media.matches);
    update();
    media.addEventListener("change", update);
    return () => media.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    if (!isDesktopPopup) return;

    if (window.opener) window.opener = null;
    window.focus();
    document.title = "Spacetica — Ventana de juego";

    const fitPortraitWindow = () => {
      const viewportHeight = window.innerHeight;
      const targetViewportWidth = Math.min(
        430,
        Math.max(320, Math.round(viewportHeight * 9 / 19.5)),
      );
      const browserFrameWidth = Math.max(0, window.outerWidth - window.innerWidth);
      const targetOuterWidth = Math.min(
        window.screen.availWidth,
        targetViewportWidth + browserFrameWidth,
      );

      if (Math.abs(window.innerWidth - targetViewportWidth) > 2) {
        window.resizeTo(targetOuterWidth, window.outerHeight);
      }
    };

    fitPortraitWindow();
    window.addEventListener("resize", fitPortraitWindow);
    return () => window.removeEventListener("resize", fitPortraitWindow);
  }, [isDesktopPopup]);

  function openGameWindow() {
    const targetUrl = new URL(window.location.href);
    targetUrl.searchParams.set("spaceticaWindow", "1");

    const height = Math.min(1050, window.screen.availHeight);
    const browserFrameWidth = Math.max(0, window.outerWidth - window.innerWidth);
    const browserFrameHeight = Math.max(0, window.outerHeight - window.innerHeight);
    const estimatedViewportHeight = Math.max(0, height - browserFrameHeight);
    const gameViewportWidth = Math.min(
      430,
      Math.max(320, Math.round(estimatedViewportHeight * 9 / 19.5)),
    );
    const width = Math.min(
      window.screen.availWidth,
      gameViewportWidth + browserFrameWidth,
    );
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
      data-popup={isDesktopPopup ? "true" : "false"}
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
