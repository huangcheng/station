import { createFileRoute } from "@tanstack/react-router"
import { EmptyState, Layout } from "@/components/shell"

/** The Overview › Status page. Its content arrives with Task 4; the
 * shell and the session guard are what this proves first. */
export const Route = createFileRoute("/_app/")({
  component: () => (
    <Layout title="Status" group="Overview" description="What is on air.">
      <EmptyState title="Nothing to show yet" description="The status table arrives with the next task." />
    </Layout>
  ),
})
