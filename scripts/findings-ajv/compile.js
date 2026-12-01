// Compiles a JSON Schema with Ajv's default draft (07) in strict mode, as the Claude Code CLI
// checks --json-schema. Exits 1 with Ajv's error if it doesn't compile.
// Usage: node compile.js SCHEMA
"use strict";
const fs = require("fs");
const Ajv = require("ajv");

const schema = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
try {
  new Ajv({ strict: true }).compile(schema);
} catch (e) {
  console.error(`The schema doesn't compile with Ajv in strict mode: ${e.message}`);
  process.exit(1);
}
console.log("The schema compiles with Ajv in strict mode");
