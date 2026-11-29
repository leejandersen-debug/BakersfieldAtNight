import Link from "next/link";
import { redirect } from "next/navigation";
import { SignUpForm } from "../auth-forms";
import { MIN_PASSWORD, signUpOpen } from "@/lib/auth";
import { withUser } from "@/lib/db";
import { dbProblem } from "@/lib/db-status";
import { currentUserId } from "@/lib/session";

export default async function SignUpPage() {
  if (await dbProblem()) return null; // the layout shows the reason
  if (await currentUserId()) redirect("/");
  if (!signUpOpen()) {
    return (
      <main className="auth-page">
        <div className="auth-form">
          <h2>Sign-up is closed</h2>
          <p>New accounts can&apos;t be created on this site.</p>
          <p><Link className="button" href="/signin">Sign in</Link></p>
        </div>
      </main>
    );
  }
  const hasAccounts = await withUser(null, async (db) =>
    (await db.query("select auth_has_accounts() as yes")).rows[0].yes as boolean);
  return <main className="auth-page"><SignUpForm firstAccount={!hasAccounts} minPassword={MIN_PASSWORD} /></main>;
}
