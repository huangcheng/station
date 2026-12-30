/** Local wall time by default, or the studio's solar lighting hour. */
export function daypart(hour: number) {
  if (hour < 5.5 || hour >= 19) return "Night"
  if (hour < 11) return "Morning"
  if (hour < 13) return "Noon"
  if (hour < 17) return "Afternoon"
  return "Evening"
}
