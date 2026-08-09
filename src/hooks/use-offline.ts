/**
 * useOffline — отслеживает состояние сети.
 * Показывает баннер когда нет интернета.
 * Также регистрирует Service Worker.
 */
import { useEffect, useState } from "react";

declare const __APP_VERSION__: string;

export function useOffline() {
  // На сервере navigator.onLine недоступен → стартуем как «онлайн»,
  // реальное состояние читаем после гидратации.
  const [isOffline, setIsOffline] = useState(false);

  useEffect(() => {
    const sync = () => setIsOffline(!navigator.onLine);
    sync();

    window.addEventListener("online", sync);
    window.addEventListener("offline", sync);
    return () => {
      window.removeEventListener("online", sync);
      window.removeEventListener("offline", sync);
    };
  }, []);

  return isOffline;
}

// Регистрируем Service Worker один раз
export function registerServiceWorker() {
  if (typeof window === "undefined") return;
  if (!("serviceWorker" in navigator)) return;
  // В dev SW мешает HMR
  if (import.meta.env.DEV) return;


  const version =
    typeof __APP_VERSION__ === "string" ? __APP_VERSION__ : "dev";

  const register = async () => {
    try {
      const reg = await navigator.serviceWorker.register(
        `/sw.js?v=cenomer-${version}`,
        { scope: "/" },
      );
      // Проверяем обновление каждый час
      setInterval(() => void reg.update(), 60 * 60 * 1000);
    } catch (err) {
      console.warn("[SW] Ошибка регистрации:", err);
    }
  };

  if (document.readyState === "complete") void register();
  else window.addEventListener("load", () => void register());
}

