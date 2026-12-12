import { log } from "@/lib/log";
import { deliveryPage, notFoundPage, readDelivery, TOKEN_SHAPE, unavailableDeliveryPage } from "@/lib/delivery";

// The recipient's page: /d/<token>. The link is the pass, so there is no sign-in. It opens one
// delivery, read-only, and nothing else. A link that doesn't match exactly gets the same "not found".
// It's a route handler, not a page, so it leaves out the site's layout and analytics.

export async function GET(_request: Request, { params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  if (!TOKEN_SHAPE.test(token)) return notFoundPage();
  try {
    const delivery = await readDelivery(token);
    return delivery ? deliveryPage(delivery) : notFoundPage();
  } catch (err) {
    // Code only, and never the token.
    log.error("delivery_read_failed", { code: (err as { code?: string }).code ?? "unknown" });
    return unavailableDeliveryPage();
  }
}
