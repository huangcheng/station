import { useEffect, useRef, useState } from "react"
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "@/components/ui/command"
import { Dialog, DialogContent, DialogTrigger } from "@/components/ui/dialog"
import { Link, useLocation, useNavigate } from "@tanstack/react-router"
import {
  CalendarClock,
  Waypoints,
  RadioTower,
  BellRing,
  Network,
  ServerCog,
  Activity,
  Library,
  ListMusic,
  LogOut,
  Menu,
  Search,
  ArrowUpRight,
  Radio,
  ScrollText,
  Wrench,
  type LucideIcon,
} from "lucide-react"
import { useSession, useDeviceHash } from "@/session"
import { Button } from "@/components/ui/button"
import { Sheet, SheetContent, SheetTitle, SheetTrigger } from "@/components/ui/sheet"
import {
  useSidebar,
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@/components/ui/sidebar"

// ---------- navigation ----------

type Section = "Status" | "Playlists" | "Library" | "Routing" | "Operations" | "Fleet"

export const STATUS_HASH = "status"

const NAV: readonly {
  group: "Broadcast" | "Station"
  section: Section
  tab?: string
  name: string
  path:
    | "/console"
    | "/console/programming"
    | "/console/network"
    | "/console/fleet"
    | "/console/operations"
    | "/console/routing"
    | "/console/cluster"
    | "/playlists"
    | "/library"
    | "/logs"
    | "/maintenance"
  hash?: string
  icon: LucideIcon
}[] = [
  {
    group: "Broadcast",
    section: "Status",
    name: "Status",
    icon: Activity,
    path: "/console",
    hash: STATUS_HASH,
  },
  {
    group: "Broadcast",
    section: "Playlists",
    name: "Playlists",
    tab: "All playlists",
    icon: ListMusic,
    path: "/playlists",
  },
  {
    group: "Broadcast",
    section: "Playlists",
    name: "Programming",
    icon: CalendarClock,
    path: "/console/programming",
  },
  { group: "Broadcast", section: "Library", name: "Library", tab: "Tracks", icon: Library, path: "/library" },
  { group: "Broadcast", section: "Library", name: "Maintenance", icon: Wrench, path: "/maintenance" },
  { group: "Broadcast", section: "Routing", name: "Routing", icon: RadioTower, path: "/console/routing" },
  {
    group: "Station",
    section: "Operations",
    name: "Operations",
    tab: "Health",
    icon: BellRing,
    path: "/console/operations",
  },
  { group: "Station", section: "Operations", name: "Logs", icon: ScrollText, path: "/logs" },
  {
    group: "Station",
    section: "Fleet",
    name: "Fleet",
    tab: "Topology",
    icon: Waypoints,
    path: "/console/fleet",
  },
  { group: "Station", section: "Fleet", name: "Network", icon: Network, path: "/console/network" },
  { group: "Station", section: "Fleet", name: "Cluster", icon: ServerCog, path: "/console/cluster" },
]

const primary = NAV.filter((item) => item.section === item.name)
const groups = [...new Set(primary.map((item) => item.group))]

function usePage() {
  const pathname = useLocation({ select: (s) => s.pathname })
  return NAV.find(
    ({ path }) => pathname === path || (path === "/playlists" && pathname.startsWith("/playlists/")),
  )
}

export function SectionLinks() {
  const deviceHash = useDeviceHash()
  const page = usePage()
  const { observer, dj, device } = useSession()
  if (!page || observer || dj) return null
  const links = NAV.filter((item) => item.section === page.section)
  if (links.length < 2) return null
  return (
    <nav className="console-tabs" aria-label={page.section + " views"}>
      {links.map((item) => (
        <Link
          key={item.path}
          to={item.path} hash={deviceHash(item.path)}
          aria-current={page === item ? "page" : undefined}
          aria-label={item.name === "Cluster" ? "Manage cluster" : undefined}
        >
          {device && item.path === "/maintenance" ? "Gateway maintenance" : item.tab ?? item.name}
        </Link>
      ))}
    </nav>
  )
}

export function StudioMenu({ className }: { className: string }) {
  const deviceHash = useDeviceHash()
  const { logout } = useSession()
  return (
    <Sheet>
      <SheetTrigger className={className} aria-label="Open console menu">
        <Menu size={18} />
      </SheetTrigger>
      <SheetContent className="station-console gap-5 overflow-y-auto px-5 py-8">
        <SheetTitle>Station Console</SheetTitle>
        <nav className="grid gap-1">
          {primary.map(({ name, path, hash, icon: Icon }) => (
            <Link
              key={path}
              to={path}
              hash={hash ?? deviceHash(path)}
              className="flex items-center gap-3 rounded-lg p-3 text-sm hover:bg-muted"
            >
              <Icon size={17} />
              {name}
            </Link>
          ))}
        </nav>
        <Button variant="outline" onClick={logout}>
          <LogOut />
          Sign out
        </Button>
      </SheetContent>
    </Sheet>
  )
}

export function BrandMark() {
  return (
    <div className="flex items-center gap-2.5">
      <img src="/favicon.svg" alt="" className="size-8" />
      <span className="text-xl leading-none font-semibold tracking-[-.05em]">
        Station <span className="font-normal opacity-70">Console</span>
      </span>
    </div>
  )
}

export function PageFinder() {
  const deviceHash = useDeviceHash()
  const { observer, dj } = useSession()
  const navigate = useNavigate()
  const [open, setOpen] = useState(false)
  const allowed = !observer && !dj
  useEffect(() => {
    if (!allowed) return
    function shortcut(e: KeyboardEvent) {
      if (!(e.metaKey || e.ctrlKey) || e.key.toLowerCase() !== "k" || e.defaultPrevented) return
      if (document.querySelector('[role="dialog"], [role="alertdialog"]')) return
      e.preventDefault()
      setOpen(true)
    }
    window.addEventListener("keydown", shortcut)
    return () => window.removeEventListener("keydown", shortcut)
  }, [allowed])
  if (!allowed) return null
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button
          variant="ghost"
          size="sm"
          aria-label="Find a page"
          aria-keyshortcuts="Control+k Meta+k"
          className="console-finder"
        >
          <Search />
          <span className="hidden sm:inline">Go to page</span>
          <kbd className="ml-auto hidden rounded bg-card px-1.5 py-1 text-[11px] leading-none text-foreground sm:inline">
            {/Mac/.test(navigator.platform) ? "⌘" : "Ctrl+"}K
          </kbd>
        </Button>
      </DialogTrigger>
      <DialogContent title="Go to page" className="gap-3 p-4">
        <Command label="Console pages">
          <CommandInput placeholder="Find a page…" />
          <CommandList>
            <CommandEmpty>No matching pages</CommandEmpty>
            {NAV.map(({ path, hash, name, group, section, icon: Icon }) => (
              <CommandItem
                key={path}
                value={name}
                onSelect={() => {
                  setOpen(false)
                  void navigate({ to: path, hash: hash ?? deviceHash(path) })
                }}
              >
                <Icon /> {name}
                <span className="ml-auto text-xs text-muted-foreground">
                  {name === section ? group : section}
                </span>
              </CommandItem>
            ))}
            <CommandItem
              onSelect={() => {
                setOpen(false)
                void navigate({ to: "/console", hash: "" })
              }}
            >
              <Radio /> Broadcast studio
            </CommandItem>
          </CommandList>
        </Command>
      </DialogContent>
    </Dialog>
  )
}

export function CompactNavigation() {
  const deviceHash = useDeviceHash()
  const { isMobile } = useSidebar()
  const { observer, dj } = useSession()
  const page = usePage()
  const row = useRef<HTMLElement>(null)
  useEffect(() => {
    const nav = row.current
    const active = nav?.querySelector<HTMLElement>('[aria-current="page"]')
    if (nav && active) nav.scrollLeft = active.offsetLeft - (nav.clientWidth - active.offsetWidth) / 2
  }, [isMobile, page])
  if (!isMobile || observer || dj) return null
  return (
    <nav className="console-compact" ref={row} aria-label="Console pages">
      {primary.map(({ path, hash, name, icon: Icon }) => (
        <Link
          key={path}
          to={path}
          hash={hash ?? deviceHash(path)}
          aria-current={page?.section === name ? "page" : undefined}
          activeOptions={{ includeHash: true }}
        >
          <Icon aria-hidden size={16} />
          {name}
        </Link>
      ))}
    </nav>
  )
}

export function AppSidebar() {
  const deviceHash = useDeviceHash()
  const page = usePage()
  const { logout, observer } = useSession()
  const { setOpenMobile } = useSidebar()

  // The guard under _app does the navigating once the session is gone,
  // and remembers the page the operator was on. Navigating here as well
  // would race it and record the sign-in page as the place to return to.
  const signOut = () => logout()

  return (
    <Sidebar className="border-none">
      <SidebarHeader className="h-16 justify-center px-6">
        {observer ? (
          <BrandMark />
        ) : (
          <Link to="/console" aria-label="Open broadcast studio">
            <BrandMark />
          </Link>
        )}
      </SidebarHeader>
      <SidebarContent className="gap-0 pb-4">
        {!observer && (
          <Link to="/console" className="console-studio-link">
            <span>
              <Radio size={15} aria-hidden />
            </span>
            Broadcast studio <ArrowUpRight size={15} className="ml-auto opacity-60" />
          </Link>
        )}
        {groups
          .filter((group) => !observer || group === "Station")
          .map((group) => (
            <SidebarGroup key={group} className="px-4 pt-4 pb-0">
              <SidebarGroupLabel className="h-7 px-2 text-[13px] font-medium text-muted-foreground">
                {group}
              </SidebarGroupLabel>
              <SidebarGroupContent>
                <SidebarMenu>
                  {NAV.filter(
                    (n) => n.group === group && (observer ? n.name === "Network" : n.name === n.section),
                  ).map((n) => (
                    <SidebarMenuItem key={n.path}>
                      <SidebarMenuButton asChild isActive={observer ? n === page : page?.section === n.name}>
                        <Link to={n.path} hash={n.hash ?? deviceHash(n.path)} onClick={() => setOpenMobile(false)}>
                          <n.icon aria-hidden />
                          {n.name}
                        </Link>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  ))}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
          ))}
      </SidebarContent>
      <SidebarGroup className="mt-auto border-t border-sidebar-border px-4 py-3">
        <SidebarGroupContent>
          <SidebarMenu>
            <SidebarMenuItem>
              <SidebarMenuButton onClick={signOut}>
                <LogOut />
                Sign out
              </SidebarMenuButton>
            </SidebarMenuItem>
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>
    </Sidebar>
  )
}
