import Link from "next/link";
import { PAGE_SIZE, type Paging } from "@/lib/paging";

// "Showing 51–100 of 2,380" with First / Previous / Next / Last links. Hidden when it all fits on one page.
export function Pager({ label, paging, href }: { label: string; paging: Paging; href: (page: number) => string }) {
  const { page, pages, total, offset } = paging;
  if (pages === 1) return null;
  const link = (text: string, to: number, on: boolean) =>
    on ? <Link href={href(to)} prefetch={false}>{text}</Link> : <span className="muted">{text}</span>;
  return (
    <nav className="pager" aria-label={label}>
      <span>
        Showing {(offset + 1).toLocaleString("en-US")}–{Math.min(offset + PAGE_SIZE, total).toLocaleString("en-US")} of{" "}
        {total.toLocaleString("en-US")}
      </span>
      {link("First", 1, page > 1)}
      {link("Previous", page - 1, page > 1)}
      <span>Page {page} of {pages}</span>
      {link("Next", page + 1, page < pages)}
      {link("Last", pages, page < pages)}
    </nav>
  );
}
