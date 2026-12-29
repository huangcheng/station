import { Link, useLocation } from "@tanstack/react-router"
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
  Radio,
  ScrollText,
  Wrench,
  type LucideIcon,
} from "lucide-react"
import { useSession } from "@/session"
import { Button } from "@/components/ui/button"
import { Sheet, SheetContent, SheetTitle, SheetTrigger } from "@/components/ui/sheet"
import {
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

export type NavGroup = "Overview" | "Configure" | "Observe" | "System"

export const STATUS_HASH = "status"

const NAV: readonly {
  group: NavGroup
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
  { group: "Overview", name: "Status", icon: Activity, path: "/console", hash: STATUS_HASH },
  { group: "Configure", name: "Playlists", icon: ListMusic, path: "/playlists" },
  { group: "Configure", name: "Programming", icon: CalendarClock, path: "/console/programming" },
  { group: "Configure", name: "Routing", icon: RadioTower, path: "/console/routing" },
  { group: "Configure", name: "Library", icon: Library, path: "/library" },
  { group: "Observe", name: "Network", icon: Network, path: "/console/network" },
  { group: "Observe", name: "Operations", icon: BellRing, path: "/console/operations" },
  { group: "Observe", name: "Logs", icon: ScrollText, path: "/logs" },
  { group: "System", name: "Fleet", icon: Waypoints, path: "/console/fleet" },
  { group: "System", name: "Cluster", icon: ServerCog, path: "/console/cluster" },
  { group: "System", name: "Maintenance", icon: Wrench, path: "/maintenance" },
]

const groups = [...new Set(NAV.map((item) => item.group))]

export function StudioMenu({ className }: { className: string }) {
  const { logout } = useSession()
  return (
    <Sheet>
      <SheetTrigger className={className} aria-label="Open console menu">
        <Menu size={18} />
      </SheetTrigger>
      <SheetContent className="gap-5 px-5 py-8">
        <SheetTitle>Station Console</SheetTitle>
        <nav className="grid gap-1">
          {NAV.map(({ name, path, hash, icon: Icon }) => (
            <Link
              key={path}
              to={path}
              hash={hash}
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

function BrandMark() {
  return (
    <div className="flex items-center gap-3">
      <img src="/favicon.svg" alt="" className="size-9" />
      <div className="flex flex-col gap-0.5">
        <span className="text-[18px] leading-none font-semibold tracking-tight">Station</span>
        <span className="text-[11px] leading-none tracking-wide text-sidebar-foreground/55">console</span>
      </div>
    </div>
  )
}

export function AppSidebar() {
  const pathname = useLocation({ select: (s) => s.pathname })
  const { logout, observer } = useSession()

  // The guard under _app does the navigating once the session is gone,
  // and remembers the page the operator was on. Navigating here as well
  // would race it and record the sign-in page as the place to return to.
  const signOut = () => logout()

  return (
    <Sidebar className="border-sidebar-border">
      <SidebarHeader className="border-b border-sidebar-border px-5 py-5">
        {observer ? (
          <BrandMark />
        ) : (
          <Link to="/console" aria-label="Open broadcast studio">
            <BrandMark />
          </Link>
        )}
      </SidebarHeader>
      <SidebarContent className="gap-2 py-4">
        {!observer && (
          <Link
            to="/console"
            className="mx-4 flex items-center gap-3 rounded-lg border border-sidebar-border bg-sidebar-accent px-3 py-3 text-sm font-medium hover:text-sidebar-primary"
          >
            <Radio size={17} />
            Broadcast studio
          </Link>
        )}
        {groups
          .filter((group) => !observer || group === "Observe")
          .map((group) => (
            <SidebarGroup key={group} className="px-3 py-1">
              <SidebarGroupLabel className="h-6 px-2 text-[11px] font-medium tracking-wide text-sidebar-foreground/55 uppercase">
                {group}
              </SidebarGroupLabel>
              <SidebarGroupContent>
                <SidebarMenu>
                  {NAV.filter((n) => n.group === group && (!observer || n.path === "/console/network")).map(
                    (n) => (
                      <SidebarMenuItem key={n.path}>
                        <SidebarMenuButton
                          asChild
                          isActive={
                            pathname === n.path ||
                            (n.path === "/playlists" && pathname.startsWith("/playlists/"))
                          }
                        >
                          <Link to={n.path} hash={n.hash}>
                            <n.icon aria-hidden />
                            {n.name}
                          </Link>
                        </SidebarMenuButton>
                      </SidebarMenuItem>
                    ),
                  )}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
          ))}
      </SidebarContent>
      <SidebarGroup className="mt-auto px-3 pb-4">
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
