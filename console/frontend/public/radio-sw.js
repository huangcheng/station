// Only public page navigations get a fallback. Never intercept audio, API or Console requests.
self.addEventListener("fetch", event => {
    const { request } = event
    const url = new URL(request.url)
    if (request.mode !== "navigate" || url.origin !== self.location.origin ||
        !(url.pathname === "/" || url.pathname.startsWith("/listen/"))) return
    event.respondWith(fetch(request).catch(() => new Response(
        '<!doctype html><html lang="en"><meta name="viewport" content="width=device-width"><title>Station FM</title><body style="background:#122c2c;color:white;font:18px system-ui;padding:10%"><h1>Station FM</h1><p>Reconnect to the internet to listen live.</p><a href="" style="color:#ffae78">Try again</a></body></html>',
        {headers:{"Content-Type":"text/html; charset=utf-8","Cache-Control":"no-store"}})))
})
