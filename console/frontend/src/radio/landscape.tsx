import { memo, useEffect, useState } from "react"
import { daypart } from "@/studio/daypart"

function localPhase() {
  const now = new Date()
  return daypart(now.getHours() + now.getMinutes() / 60)
}

// A lightweight station ident. No WebGL, audio or location access.
export const Landscape = memo(function Landscape() {
  const [phase, setPhase] = useState(localPhase)
  useEffect(() => {
    const update = () => setPhase(localPhase())
    const timer = setInterval(update, 60000)
    document.addEventListener("visibilitychange", update)
    return () => {
      clearInterval(timer)
      document.removeEventListener("visibilitychange", update)
    }
  }, [])
  const night = phase === "Night"
  const height = { Morning: 142, Noon: 83, Afternoon: 112, Evening: 163, Night: 100 }[phase]
  return (
    <svg
      className="radio-landscape"
      data-phase={phase}
      viewBox="0 0 720 340"
      preserveAspectRatio="xMaxYMid slice"
      aria-hidden="true"
    >
      <defs>
        <linearGradient id="fm-sky" x2="0" y2="1">
          <stop stopColor="var(--sky)" />
          <stop offset=".57" stopColor="var(--haze)" />
          <stop offset=".78" stopColor="var(--horizon)" />
        </linearGradient>
        <radialGradient id="fm-glow">
          <stop stopColor="#fff5ca" stopOpacity=".5" />
          <stop offset="1" stopColor="#ffbd7a" stopOpacity="0" />
        </radialGradient>
        <path
          id="fm-fir"
          d="M0 0l-4-1 2-19-13 2 7-8-12 2 13-16-9 3 11-17-7 3 9-16-5 2 8-25 7 24-4-1 8 15-7-2 13 17-10-3 12 16-11-2 7 8-14-2 2 20Z"
        />
        <g id="fm-woods">
          {[0.6, 0.39, 0.84, 0.55, 0.74, 1, 0.52, 0.72, 0.56, 0.92, 0.58, 0.38].map((s, i) => (
            <use key={i} href="#fm-fir" transform={`translate(${i * 13} 0) scale(${s})`} />
          ))}
        </g>
      </defs>
      <path fill="url(#fm-sky)" d="M0 0h720v340H0z" />
      {night && (
        <path
          d="M220 67h1m43-43h1m38 18h1m35 70h1m-12-94h1m53 43h1m48-29h1m-21 119h1m27-82h1m22 44h1m27-99h1m77 81h1m34-70h1m24 47h1m19 27h1m29-60h1m21 81h1m-79-2h1m-39 20h1m84 24h1m-13-104h1"
          stroke="#fff9e3"
          strokeWidth="1.6"
          strokeLinecap="round"
          opacity=".8"
        />
      )}
      <circle cx="363" cy={height} r="179" fill="url(#fm-glow)" />
      <circle cx="363" cy={height} r={night ? 31 : 49} fill="#fff2c9" />
      <g fill="#ffe4bb" opacity={night ? 0.17 : 0.45}>
        <path d="m237 123 61-5 11-4 16 1 34 7 43 2-206 2zM403 144l56-3 19-5 33 5 95 3zM593 93l40-5 19-6 37 5 31-1v7zM224 156l66-5 8-4 41 5 51 4z" />
      </g>
      <path
        fill="var(--ridge)"
        d="M0 155l154-26 86 49 30-6 28 12 42-13 18 7 48-16 59 26 48-9 37 4 67-30 18 2 55-26 30 7v204H0Z"
      />
      <path
        fill="#265456"
        opacity=".68"
        d="M0 127l161 12 111 69 23-4 77 24 53-30 28 2 25-15 47 19 52-11 31 6 75-35 37 10v166H0Z"
      />
      <path fill="#1e4245" d="M0 181l132-26 42 14 79 58 58 9 41 14 34-5 116 21 91-31 51-38 76-21v164H0Z" />
      <g fill="#163538">
        <use href="#fm-woods" transform="translate(242 258) rotate(13) scale(.52)" />
        <use href="#fm-woods" transform="translate(304 270) rotate(10) scale(.48)" />
        <use href="#fm-woods" transform="translate(592 264) rotate(-21) scale(.57)" />
        <use href="#fm-woods" transform="translate(650 238) rotate(-21) scale(.67)" />
        <path d="M0 181l206 45 136 44 88 1 163-16 127-52v137H0Z" />
      </g>
      <g transform="translate(510 0)">
        <g stroke="#ffecd1" fill="none" opacity=".55" strokeWidth="1.5">
          {[14, 25, 37].map((r) => (
            <path
              key={r}
              d={`M${-r * 0.72} ${54 - r * 0.7}a${r} ${r} 0 0 0 0 ${r * 1.4}M${r * 0.72} ${54 - r * 0.7}a${r} ${r} 0 0 1 0 ${r * 1.4}`}
            />
          ))}
        </g>
        <g stroke="#152c30" fill="none">
          <path d="M-108 266-5 119m10 0 103 138M-64 257-8 169m16 0 56 81" strokeWidth=".85" />
          <path
            d="M0 54v33m-20 160L-4 87h8l16 160M-10 95h20m-23 37h26m-31 49h36m-41 46h46"
            strokeWidth="3.5"
          />
          <path
            d="m-5 96 13 36h-16L5 96m-13 36 20 49h-24l20-49m-20 49 29 46h-34l29-46m-28 23h32m-26-49h20"
            strokeWidth="2"
          />
          <path d="M-9 90v-12m18 12v-12m-20 51v-16m22 16v-16" strokeWidth="3" />
        </g>
        <path d="M-4 86h8m-10 23H6m-15 34H9m-23 48h28" stroke="#cf5630" strokeWidth="4" />
        <circle cy="54" r="11" fill="#ff7635" opacity=".28" />
        <circle cy="54" r="4.5" fill="#ff8953" stroke="#ffe1a2" strokeWidth="1.5" />
      </g>
      <g fill="#10282b">
        <path d="m0 229 242 18 93 37 74-23 44-18 73-6 40 7 62 18 92-10v88H0Z" />
        <path d="M421 257v-29l25-14 27 14v22zM416 229l30-19 33 19h-6l-27-14-25 14zM428 225v-18h6v13" />
        <path fill="#ffc78a" d="M429 230h6v8h-6zm9 0h6v8h-6zm17 0h9v13h-9z" />
        <use href="#fm-woods" transform="translate(564 269) rotate(9) scale(.43)" />
        <use href="#fm-woods" transform="translate(624 284) rotate(-21) scale(.93)" />
        <use href="#fm-woods" transform="translate(110 262) rotate(12) scale(1.33)" />
      </g>
      <g fill="#0a1e21">
        <use href="#fm-woods" transform="translate(177 330) rotate(12) scale(1.26)" />
        <use href="#fm-woods" transform="translate(625 362) rotate(-17) scale(1.56)" />
        <path d="M0 253q240 16 339 56t381-31v62H0Z" />
      </g>
    </svg>
  )
})
