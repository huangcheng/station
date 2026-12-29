// An unavailable analyser must never produce a silence alarm.
export function monitorHealth() {
  let previous: number | undefined
  let stalled = 0
  let silent = 0
  return (position: number, rms: number | null) => {
    const progressing = previous === undefined || position > previous
    previous = position
    stalled = progressing ? 0 : stalled + 1
    silent = progressing && rms !== null && rms < 0.001 ? silent + 1 : 0
    if (stalled >= 10) return "Local monitor stalled for 10 seconds."
    if (silent >= 10) return "Local monitor below −60 dB for 10 seconds."
    return null
  }
}
