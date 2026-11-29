import { sendTestEmail } from "../auth-actions";
import { Flash, type FlashParams } from "../flash";
import { withUser } from "@/lib/db";
import { dbProblem } from "@/lib/db-status";
import { listProfiles } from "@/lib/queries";
import { currentUserId } from "@/lib/session";

export default async function AdminPage({ searchParams }: { searchParams: FlashParams }) {
  if (await dbProblem()) return null; // the layout shows the reason
  const sp = await searchParams;
  const me = await currentUserId();
  const profiles = await withUser(me, listProfiles);
  if (!profiles.find((p) => p.id === me)?.is_admin) return <main><h1>Admin</h1><p className="notice">Admins only. Sign in with the administrator account to use this page.</p></main>;

  return (
    <main>
      <h1>Admin</h1>
      <Flash ok={sp.ok} error={sp.error} />

      <section className="card">
        <h2 className="tight">Email</h2>
        <p>Send a test email to your own address to check that the site can send email.</p>
        <form action={sendTestEmail}><button className="primary">Send a test email</button></form>
      </section>
    </main>
  );
}
