const { appendFileSync } = require("node:fs");
const phase = require("node:path").basename(process.argv[1], ".js");
appendFileSync(process.env.GITHUB_ENV, "ACTION_OUTPUT_" + phase.toUpperCase() + "=" + phase + "\n");
