// Checks the GraphQL query that plugins/agent-loop/skills/agent-loop/trackers/
// orca-wait-changes.sh sends against schema.graphql, a pinned copy of Orca's
// schema. A shell script can't use a generated client, so this check is what
// turns a query that no longer matches the schema into a CI failure. It also
// checks that the script reads every field it selects, and selects every field
// it reads. Moving the script to a newer Orca means copying that Orca's schema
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

// The script reads these fields from the answer with jq: .data.changes.cursor,
// .hasMore, .missedEvents, and each event's fields in its event line.
const reads = {
  changes: ['events', 'cursor', 'hasMore', 'missedEvents'],
  events: ['cursor', 'event', 'occurredAt', 'taskId', 'projectId', 'decisionId'],
};
const selected = {};
visit(document, {
  Field(node) {
    if (node.selectionSet) {
      selected[node.name.value] = node.selectionSet.selections.map((s) => s.name.value);
    }
  },
});
for (const [field, names] of Object.entries(reads)) {
  const got = selected[field] ?? [];
  for (const name of names) {
    if (!got.includes(name)) fail(`query: ${field} doesn't select ${name}, which the script reads`);
  }
  for (const name of got) {
    if (!names.includes(name)) fail(`query: ${field} selects ${name}, which the script never reads`);
  }
}

if (failed) process.exit(1);
console.log('orca-wait-changes.sh: its query matches the pinned Orca schema');
