// Page numbers for long lists. Pages start at 1.
export const PAGE_SIZE = 50;

// Turns ?page=… into a real page: anything that isn't a whole number from 1 up means page 1,
// and a page past the end (say, after deleting the last item on it) means the last page.
export function pageOf(value: string | string[] | undefined, total: number) {
  const pages = Math.max(1, Math.ceil(total / PAGE_SIZE));
  const asked = typeof value === "string" && /^[1-9]\d{0,8}$/.test(value) ? Number(value) : 1;
  const page = Math.min(asked, pages);
  return { page, pages, total, offset: (page - 1) * PAGE_SIZE };
}

export type Paging = ReturnType<typeof pageOf>;
