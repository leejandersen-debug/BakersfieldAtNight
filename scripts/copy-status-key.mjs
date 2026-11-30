// Copies the status page key to the clipboard without showing it (macOS).
//   npm run status:key:local   npm run status:key:live
// It reads the file itself, so a STATUS_KEY set in the terminal can't replace the file's key.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { parseEnv } from "node:util";

const stop = (why) => {
  console.error(`Nothing was copied: ${why}.`);
  process.exit(1);
};

let key;
try {
  key = parseEnv(readFileSync(process.argv[2], "utf8")).STATUS_KEY;
} catch {
  stop("can't read the settings file");
}
if (!/^[A-Za-z0-9_-]{32,200}$/.test(key ?? "")) stop("STATUS_KEY is missing or isn't valid");
if (spawnSync("pbcopy", { input: key }).status !== 0) stop("the clipboard isn't available");
console.log("Key copied. Paste it into the status page, then copy something else so it isn't left on your clipboard.");
