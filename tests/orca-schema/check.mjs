// Checks the GraphQL query that plugins/agent-loop/skills/agent-loop/trackers/
// orca-wait-changes.sh sends against schema.graphql, a pinned copy of Orca's
// schema. A shell script can't use a generated client, so this check is what
// turns a query that no longer matches the schema into a CI failure. It also
// checks that the script reads every field it selects, and selects every field
// it reads, taking the reads from the script's own code. Moving the script to a newer Orca means copying that Orca's schema
// here first (its Source line names the commit).
//
// Usage: node check.mjs [script] [schema]
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildSchema, parse, validate, visit } from 'graphql';

const here = dirname(fileURLToPath(import.meta.url));
const scriptPath =
  process.argv[2] ??
  join(here, '../../plugins/agent-loop/skills/agent-loop/trackers/orca-wait-changes.sh');
const schemaPath = process.argv[3] ?? join(here, 'schema.graphql');

const script = readFileSync(scriptPath, 'utf8');
const queries = [...script.matchAll(/^QUERY='([^']*)'$/gm)].map((m) => m[1]);
if (queries.length !== 1) {
  console.error(`${scriptPath}: expected one QUERY='...' line, found ${queries.length}`);
  process.exit(1);
}

let failed = false;
const fail = (message) => {
  console.error(message);
  failed = true;
};

const schema = buildSchema(readFileSync(schemaPath, 'utf8'));
const document = parse(queries[0]);
for (const error of validate(schema, document)) fail(`query: ${error.message}`);

// The fields the script reads, taken from its code: every `.name` outside its
// comments and the QUERY line, which is how jq reads a field. `.data.changes`
// is the GraphQL answer's envelope around the query's root field, so it counts
// as reading `changes`. A name the query doesn't select fails the check unless
// it is listed here with where it comes from.
const NOT_FROM_QUERY = {
  errors: "the GraphQL answer's error list",
  extensions: "a GraphQL error's extensions",
  code: "a GraphQL error's code, in its extensions",
  message: "a GraphQL error's message",
  authorLabel: "a COMMENT_ADDED event's data, as Orca's docs/webhooks.md lists it",
};

function fieldReads(text) {
  const code = text
    .split('\n')
    .filter((line) => !/^\s*#/.test(line) && !/^QUERY='/.test(line))
    .map((line) => line.replace(/\s#\s.*$/, ''))
    .join('\n')
    .replaceAll(/\.data\.changes\b/g, '.changes');
  // A path such as .errors or .extensions.code, not after a letter, digit, _
  // or $, as in a file name or "$FILE.tmp".
  const paths = code.matchAll(/(?<![\w$])(?:\.[A-Za-z_]\w*)+/g);
  return new Set([...paths].flatMap((m) => m[0].slice(1).split('.')));
}

function fieldProblems(text, selected) {
  const reads = fieldReads(text);
  const problems = [];
  for (const name of reads) {
    if (!selected.has(name) && !(name in NOT_FROM_QUERY)) {
      problems.push(`script: reads .${name}, which the query doesn't select`);
    }
  }
  for (const name of selected) {
    if (!reads.has(name)) problems.push(`query: selects ${name}, which the script never reads`);
  }
  return problems;
}

const selected = new Set();
visit(document, {
  Field(node) {
    selected.add(node.name.value);
  },
});
for (const problem of fieldProblems(script, selected)) fail(problem);

// The check itself: a script that reads a field the query doesn't select has
// to fail it. (A script that no longer reads .hasMore has failed above.)
const misread = script.replace(/\.hasMore\b/, '.hasMoreEvents');
if (misread !== script && !fieldProblems(misread, selected).some((p) => p.includes('.hasMoreEvents'))) {
  fail('check.mjs: a script reading .hasMoreEvents passed the field check');
}

if (failed) process.exit(1);
console.log('orca-wait-changes.sh: its query matches the pinned Orca schema');
