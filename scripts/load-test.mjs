// Loads planted or practice events, marked test, so they never reach a delivery.
// See scripts/lib/load-events.mjs.
import { loadEvents } from "./lib/load-events.mjs";
await loadEvents("test");
