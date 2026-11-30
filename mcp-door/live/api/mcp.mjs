// Vercel function. vercel.json routes every path here, so nothing on this host answers
// without the token.
import { attachDatabasePool, waitUntil } from "@vercel/functions";
import { handleRequest, pools } from "../lib/door.mjs";

for (const pool of pools) attachDatabasePool(pool);

// waitUntil lets a refused visit's log line finish saving after the reply.
export default { fetch: (request) => handleRequest(request, waitUntil) };
