/** Small formats the pages share. */

export function since(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000))
  const m = Math.floor(s / 60)
  const r = s % 60
  return `${m}:${r.toString().padStart(2, "0")}`
}

export function when(unixSeconds: number): string {
  return new Date(unixSeconds * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })
}

export function base(ref: string): string {
  const i = ref.lastIndexOf("/")
  return i === -1 ? ref : ref.slice(i + 1)
}
