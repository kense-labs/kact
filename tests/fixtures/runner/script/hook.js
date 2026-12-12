const { execFileSync } = require("node:child_process");
const { basename } = require("node:path");
const phase = basename(process.argv[1], ".js").toUpperCase();
const command = process.env["INPUT_" + phase];
if (command) execFileSync("bash", ["-e", "-c", command], { stdio: "inherit" });
