import { createRoot } from 'react-dom/client';

import App from './App';
import { ErrorBoundary } from '@/components/error-boundary';

import './index.css';
import './pwa-shell.css';

createRoot(document.getElementById('root')!, {
  // Keeps caught errors off reportError(), which would raise the dev overlay.
  onCaughtError: (error, errorInfo) => {
    console.error(error, errorInfo.componentStack);
  },
}).render(
  <ErrorBoundary>
    <App />
  </ErrorBoundary>,
);

if ('serviceWorker' in navigator && import.meta.env.PROD) {
  const basePath = import.meta.env.BASE_URL;
  void navigator.serviceWorker
    .register(`${basePath}sw.js`, { scope: basePath })
    .catch((error: unknown) => {
      console.info(
        'Hermes Mission Control offline shell is unavailable.',
        error,
      );
    });
}
