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

  useEffect(() => {
    const media = window.matchMedia(DESKTOP_QUERY);
    const update = () => setIsDesktop(media.matches);
    update();
    media.addEventListener("change", update);
    return () => media.removeEventListener("change", update);
  }, []);

  useEffect(() => {
    if (isPopup) {
      // Prevent the game window from navigating the opener tab.
      if (window.opener) window.opener = null;
      window.focus();
      document.title = "Spacetica — Ventana de juego";
    }
  }, [isPopup]);

  function openGameWindow() {
    const targetUrl = new URL(window.location.href);
    targetUrl.searchParams.set("spaceticaWindow", "1");

    const features = [
      "popup=yes",
      "width=430",
      "height=932",
      "resizable=yes",
      "scrollbars=no",
      "menubar=no",
      "toolbar=no",
    ].join(",");

    const gameWindow = window.open(
      targetUrl.toString(),
      "spacetica-game",
      features,
    );

    if (!gameWindow) {
      setLaunchMessage("El navegador bloqueó la ventana. Permite ventanas emergentes para este sitio y vuelve a intentarlo.");
      return;
    }

    gameWindow.opener = null;
    gameWindow.focus();
    setLaunchMessage("Ventana de juego abierta. Puedes mantener esta pestaña como panel de acceso.");
  }

  return (
    <div className="game-host" data-popup={isPopup ? "true" : "false"}>
      {!isPopup && isDesktop ? (
        <header className="game-host__chrome">
          <div className="game-host__identity">
            <Smartphone size={17} strokeWidth={1.6} />
            <span>SPACETICA</span>
            <span className="game-host__separator">/</span>
            <span className="game-host__mode">FORMATO VERTICAL 9:19.5</span>
          </div>
          <div className="game-host__launch">
            {launchMessage ? (
              <span className="game-host__message" role="status">{launchMessage}</span>
            ) : null}
            <button type="button" className="game-host__launch-button" onClick={openGameWindow}>
              Abrir ventana de juego
              <ExternalLink size={15} strokeWidth={1.7} />
            </button>
          </div>
        </header>
      ) : null}

      <section className="portrait-device" aria-label="Spacetica, interfaz vertical">
        <div className="portrait-device__screen">{children}</div>
      </section>
    </div>
  );
}
