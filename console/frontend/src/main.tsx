import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { createRouter, RouterProvider } from '@tanstack/react-router'
import { routeTree } from './routeTree.gen'
import '@fontsource-variable/geist'
import '@fontsource-variable/geist-mono'
import './index.css'

const router = createRouter({ routeTree })

declare module '@tanstack/react-router' {
  interface Register {
    router: typeof router
  }
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <RouterProvider router={router} />
  </StrictMode>,
)

if (import.meta.env.PROD && "serviceWorker" in navigator &&
    (location.pathname === "/" || location.pathname.startsWith("/listen/"))) {
  void navigator.serviceWorker.register("/radio-sw.js").catch(() => {
    // Streaming also works in browsers without service worker storage.
  })
}
