import { useLocation, useNavigate } from "@tanstack/react-router"
import { devicePage, useSession } from "@/session"
import { useStationQuery } from "@/hooks/use-station-query"

type Device = { id: number; node: string; label: string; ready: boolean }

export function DevicePicker() {
  const path = useLocation({ select: (location) => location.pathname })
  return devicePage(path) ? <Destination path={path} /> : null
}

function Destination({ path }: { path: string }) {
  const { device } = useSession()
  const navigate = useNavigate()
  const { data, error } = useStationQuery<Device[]>("/api/devices", {
    intervalMs: 15000,
    pauseWhenHidden: true,
  })
  const devices = Array.isArray(data) ? data : []
  const target = devices.find((item) => String(item.id) === device)
  if (!devices.length && !device && !error) return null
  return (
    <label className="flex max-w-full min-w-0 items-center gap-2 text-sm">
      <span className="text-muted-foreground">Device</span>
      <select
        className="h-9 min-w-0 max-w-56 rounded-md border bg-background px-2 font-medium"
        value={device ?? ""}
        onChange={(event) => {
          if (
            (path.startsWith("/playlists/") || path === "/console/programming") &&
            !window.confirm("Switch device and discard any unsaved changes?")
          )
            return
          void navigate({
            to: path.startsWith("/playlists") ? "/playlists" : path,
            hash: event.target.value ? "device-" + event.target.value : "",
          })
        }}
      >
        <option value="">Gateway</option>
        {device && !target && (
          <option value={device} disabled>
            Device {device} · {data || error ? "unavailable" : "loading"}
          </option>
        )}
        {devices.map((item) => (
          <option key={item.id} value={item.id} disabled={!item.ready}>
            {item.label === item.node ? item.node : item.label + " · " + item.node}
            {!item.ready && " · unavailable"}
          </option>
        ))}
      </select>
      {error && <span role="alert">Device list unavailable</span>}
    </label>
  )
}
