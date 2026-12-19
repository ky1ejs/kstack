// Checks the GraphQL query that plugins/agent-loop/skills/agent-loop/trackers/
// orca-wait-changes.sh sends against schema.graphql, a pinned copy of Orca's
// schema. A shell script can't use a generated client, so this check is what
// turns a query that no longer matches the schema into a CI failure. Moving the
// script to a newer Orca means copying that Orca's schema here first (its
// Source line names the commit).
//
// It also checks, object by object, that the script reads every field the
// query selects and selects every field it reads. The reads come from the
// script's own code: the check finds each jq program in the script, works out
// from the shell what feeds it (the answer curl got, the change feed, the
// events), and follows every path and jq variable through the program to the
// object it reads from. A read it can't place, such as one on a variable the
// shell fills from a command the check doesn't follow, or an index by a key
// that isn't written out, fails the check rather than pass unchecked. A string
// made from part of the answer, by tojson, tostring or "\(...)", is followed
// through fromjson back to what it was made from. One made in a way fromjson
// can't undo by itself, with other text around it, by join, split, explode
// and implode, or by @base64 and @base64d, is followed no further, so a read
// after fromjson of it fails. Taking the elements of an object of the answer
// (.[], .[0], map, join, first, .. and the like) reads fields the check can't
// name, so that fails too. It knows the jq the script uses, not all of jq: a
// construct or builtin it doesn't know fails the check too, so that it can be
// taught.
//
// Usage: node check.mjs [script] [schema]
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  buildSchema,
  getNamedType,
  getNullableType,
  isListType,
  Kind,
  parse,
  validate,
} from 'graphql';

const here = dirname(fileURLToPath(import.meta.url));
const scriptPath =
  process.argv[2] ??
  join(here, '../../plugins/agent-loop/skills/agent-loop/trackers/orca-wait-changes.sh');
const schemaPath = process.argv[3] ?? join(here, 'schema.graphql');
const schema = buildSchema(readFileSync(schemaPath, 'utf8'));

// Shell variables that jq reads and that the script doesn't fill from jq
// itself, with what they hold. Any other variable filled by a command the
// check doesn't follow holds something it can't place.
const SHELL_INPUTS = {
  out: 'answer', // the GraphQL answer curl got
  saved_filters: 'free', // the filters the script itself saved in the cursor file
};

// Fields the query selects as a JSON string, which the script parses with
// fromjson, and the fields the script may read from that JSON, with where
// each comes from.
const JSON_FIELDS = {
  'ChangeEvent.data': {
    authorLabel: "a COMMENT_ADDED event's data, as Orca's docs/webhooks.md lists it",
    updatedAt: "a TASK_CHANGED, PROJECT_CHANGED or DECISION_CHANGED event's data, as Orca's docs/webhooks.md lists it",
  },
};

// --- types: what a jq value is, as far as the answer goes ----------------------
// obj: an object of the answer, with the fields the query selects on it
// list: a list of one type; tuple: jq -s over several inputs
// scalar: a leaf field; json: a scalar field parsed with fromjson
// text: a string that holds another type as JSON (tojson, tostring and the
// like), which fromjson turns back into that type
// free: not from Orca's answer (literals, the filters, what jq computes)
// unknown: can't be placed, so reading a field from it fails the check
// union: any of several types; union([]) is no value at all
const free = { k: 'free' };
const unknown = (why) => ({ k: 'unknown', why });
const reported = { k: 'unknown', reported: true };
const list = (of) => ({ k: 'list', of });
const text = (of) => ({ k: 'text', of });
function typeKey(t) {
  switch (t.k) {
    case 'obj':
      return `obj(${t.node.label})`;
    case 'list':
      return `list(${typeKey(t.of)})`;
    case 'text':
      return `text(${typeKey(t.of)})`;
    case 'tuple':
      return `tuple(${t.items.map(typeKey).join(',')})`;
    case 'union':
      return `union(${t.items.map(typeKey).sort().join(',')})`;
    case 'scalar':
    case 'json':
      return `${t.k}(${t.key})`;
    case 'unknown':
      return t.reported ? 'unknown!' : 'unknown';
    default:
      return t.k;
  }
}
function union(items) {
  const flat = [];
  const seen = new Set();
  for (const item of items) {
    for (const t of item.k === 'union' ? item.items : [item]) {
      if (!seen.has(typeKey(t))) {
        seen.add(typeKey(t));
        flat.push(t);
      }
    }
  }
  return flat.length === 1 ? flat[0] : { k: 'union', items: flat };
}
const members = (t) => (t.k === 'union' ? t.items : [t]);

// --- the query, as a tree of the answer's objects ----------------------------------
const node = (label, fields = {}) => ({ label, fields: new Map(Object.entries(fields)) });
const scalar = (key) => ({ type: { k: 'scalar', key } });
// GraphQL's own answer around the query's fields, with the error fields the
// script reads.
function envelope(data) {
  const extensions = node("a GraphQL error's extensions", { code: scalar('a GraphQL error code') });
  const error = node('a GraphQL error', {
    message: scalar('a GraphQL error message'),
    extensions: { type: { k: 'obj', node: extensions } },
  });
  const answer = node('the answer', {
    data: { type: { k: 'obj', node: data } },
    errors: { type: list({ k: 'obj', node: error }) },
  });
  for (const n of [extensions, error, answer]) n.own = true;
  return answer;
}
function selectionNode(label, parentType, selectionSet, problems) {
  const n = node(label);
  for (const sel of selectionSet.selections) {
    if (sel.kind !== Kind.FIELD) {
      problems.push(`query: check.mjs follows plain fields only, not a ${sel.kind}`);
      continue;
    }
    const def = parentType.getFields?.()[sel.name.value];
    if (!def) continue; // validate() says so
    const key = sel.alias?.value ?? sel.name.value;
    const path = label === "the answer's data" ? key : `${label}.${key}`;
    n.fields.set(key, {
      type: fieldType(def.type, path, `${parentType.name}.${sel.name.value}`, sel, problems),
      fromQuery: true,
      read: false,
    });
  }
  return n;
}
function fieldType(type, path, scalarKey, sel, problems) {
  const t = getNullableType(type);
  if (isListType(t)) return list(fieldType(t.ofType, path, scalarKey, sel, problems));
  if (sel.selectionSet) {
    return { k: 'obj', node: selectionNode(path, getNamedType(t), sel.selectionSet, problems) };
  }
  return { k: 'scalar', key: scalarKey };
}
function unread(n, out = []) {
  for (const [name, f] of n.fields) {
    const path = n.label === "the answer's data" ? name : `${n.label}.${name}`;
    if (f.fromQuery && !f.read) out.push(`query: selects ${path}, which the script never reads`);
    for (const t of [f.type, f.type.of]) if (t?.k === 'obj') unread(t.node, out);
  }
  return out;
}

// --- the shell: each command, with the words that matter -----------------------------
// Returns the script's pipelines, those inside $(...) too, each a list of
// commands, each a list of words. A word has lit (its text when nothing in it
// expands), var (when it is just one variable) or sub (when it is just one
// command substitution), and assign (the name, in NAME=value).
function scanShell(src) {
  const pipelines = [];
  let i = 0;
  let depth = 0;

  function skipBalanced(open, close) {
    // From just after `open` to just after its match, past quotes.
    let level = 1;
    while (i < src.length && level > 0) {
      const c = src[i];
      if (c === '\\') i += 2;
      else if (c === "'") i = src.indexOf("'", i + 1) + 1 || src.length;
      else if (c === '"') skipDouble();
      else {
        if (c === open) level++;
        else if (c === close) level--;
        i++;
      }
    }
  }
  // Skips $((...)), ${...} or $(...) at i, if there is one; the commands in
  // $(...) are scanned.
  function skipExpansion() {
    if (src.startsWith('$((', i)) {
      i += 3;
      skipBalanced('(', ')');
      i++;
    } else if (src.startsWith('$(', i)) {
      i += 2;
      commands(true);
    } else if (src.startsWith('${', i)) {
      i += 2;
      skipBalanced('{', '}');
    } else return false;
    return true;
  }
  function skipDouble() {
    i++;
    while (i < src.length && src[i] !== '"') {
      if (src[i] === '\\') i += 2;
      else if (!skipExpansion()) i++;
    }
    i++;
  }
  function word() {
    const start = i;
    const before = pipelines.length;
    while (i < src.length && !/[\s|&;()<>]/.test(src[i])) {
      const c = src[i];
      if (c === '\\') i += 2;
      else if (c === "'") i = src.indexOf("'", i + 1) + 1 || src.length;
      else if (c === '"') skipDouble();
      else if (!skipExpansion()) i++;
    }
    const subs = pipelines.slice(before).filter((p) => p.depth === depth + 1);
    const raw = src.slice(start, i);
    const w = { raw, at: start };
    const m = raw.match(/^([A-Za-z_]\w*)\+?=/);
    const value = m ? raw.slice(m[0].length) : raw;
    if (m) w.assign = m[1];
    w.value = value;
    if (/^'[^']*'$/.test(value) || /^"[^"$`\\]*"$/.test(value)) w.lit = value.slice(1, -1);
    else if (/^[^'"$`\\]*$/.test(value)) w.lit = value;
    const v = value.match(/^"?\$\{?([A-Za-z_]\w*|@)\}?"?$/);
    if (v) w.var = v[1];
    if (/^"?\$\((?!\()/.test(value) && /\)"?$/.test(value) && subs.length === 1) w.sub = subs[0];
    return w;
  }
  function commands(inSub) {
    depth++;
    let pipeline = { cmds: [], depth };
    let cmd = { words: [] };
    const endCmd = () => {
      if (cmd.words.length) pipeline.cmds.push(cmd);
      cmd = { words: [] };
    };
    const endPipeline = () => {
      endCmd();
      if (pipeline.cmds.length) pipelines.push(pipeline);
      pipeline = { cmds: [], depth };
    };
    while (i < src.length) {
      const c = src[i];
      const redirect = src.slice(i, i + 4).match(/^\d*(>>|>&|<&|>|<)/);
      if (c === '\\' && src[i + 1] === '\n') i += 2;
      else if (c === ' ' || c === '\t') i++;
      else if (c === '#') i = src.includes('\n', i) ? src.indexOf('\n', i) : src.length;
      else if (c === ')' && inSub) {
        i++;
        break;
      } else if (src.startsWith('||', i) || src.startsWith('&&', i)) {
        i += 2;
        endPipeline();
      } else if (c === '\n' || c === ';' || c === '&' || c === ')') {
        i++;
        endPipeline();
      } else if (c === '|') {
        i++;
        endCmd();
      } else if (c === '(') {
        i++;
        endPipeline();
        depth--;
        commands(true);
        depth++;
      } else if (redirect) {
        i += redirect[0].length;
        while (src[i] === ' ') i++;
        word(); // the redirection's target
      } else {
        const at = i;
        cmd.words.push(word());
        if (i === at) i++;
      }
    }
    endPipeline();
    depth--;
  }
  commands(false);
  return pipelines;
}

const KEYWORDS = new Set(['if', 'then', 'elif', 'else', 'while', 'until', 'do', '!', '{', 'time']);
// A command's name and arguments, past keywords and assignments.
function commandOf(cmd) {
  let k = 0;
  while (k < cmd.words.length && (KEYWORDS.has(cmd.words[k].raw) || cmd.words[k].assign)) k++;
  return {
    name: cmd.words[k]?.lit,
    args: cmd.words.slice(k + 1),
    assigns: cmd.words.slice(0, k).filter((w) => w.assign),
  };
}
const lineOf = (src, at) => src.slice(0, at).split('\n').length;

// A jq call: its program, its flags, its --arg and --argjson words, and the
// command before it in the pipeline, which feeds its input.
function jqCall(cmd, prev, src) {
  const { name, args } = commandOf(cmd);
  if (['command', 'exec', 'env', 'xargs', 'nice', 'timeout'].includes(name) && args.some((w) => w.lit === 'jq')) {
    return { problem: `script: check.mjs doesn't follow jq run through ${name} (line ${lineOf(src, cmd.words[0].at)})` };
  }
  if (name !== 'jq') return null;
  const call = { flags: '', vars: [], line: lineOf(src, cmd.words.find((w) => w.lit === 'jq').at), prev };
  let k = 0;
  for (; k < args.length; k++) {
    const a = args[k].lit;
    if (a === '--arg' || a === '--argjson') {
      call.vars.push({ name: args[k + 1]?.lit, json: a === '--argjson', word: args[k + 2] });
      k += 2;
    } else if (a === '--slurp') call.flags += 's';
    else if (a === '--null-input') call.flags += 'n';
    else if (a === '--raw-input') call.flags += 'R';
    else if (a === '--indent') k++;
    else if (a !== undefined && /^-[A-Za-z]+$/.test(a)) call.flags += a.slice(1);
    else if (a !== undefined && a.startsWith('--')) call.unknownFlag = a;
    else break;
  }
  call.program = args[k]?.lit;
  call.files = args.length - k - 1;
  return call;
}

// --- jq: a parser for the jq the script uses ---------------------------------------------
const JQ_KEYWORDS = new Set([
  'def', 'if', 'then', 'elif', 'else', 'end', 'as', 'and', 'or', 'reduce', 'foreach',
  'try', 'catch', 'label', 'import', 'include', '__loc__',
]);
function jqTokens(src, start = 0, untilClose = false) {
  const tokens = [];
  let i = start;
  let level = 0;
  while (i < src.length) {
    const c = src[i];
    if (/\s/.test(c)) {
      i++;
      continue;
    }
    if (c === '#') {
      while (i < src.length && src[i] !== '\n') i++;
      continue;
    }
    if (untilClose && c === '(') level++;
    if (untilClose && c === ')' && level-- === 0) return { tokens, end: i + 1 };
    const rest = src.slice(i);
    let m;
    if (c === '"') {
      const parts = [];
      let text = '';
      i++;
      while (i < src.length && src[i] !== '"') {
        if (src[i] === '\\' && src[i + 1] === '(') {
          parts.push(text);
          text = '';
          const inner = jqTokens(src, i + 2, true);
          parts.push(inner.tokens);
          i = inner.end;
        } else if (src[i] === '\\') {
          const e = src[i + 1];
          text += { n: '\n', t: '\t', r: '\r', b: '\b', f: '\f' }[e] ?? e;
          i += 2;
        } else text += src[i++];
      }
      parts.push(text);
      i++;
      tokens.push({ t: 'str', parts: parts.filter((x) => x !== '') });
      continue;
    }
    if ((m = rest.match(/^\.\.(?!\.)/))) tokens.push({ t: '..' });
    else if ((m = rest.match(/^\.([A-Za-z_]\w*)/))) tokens.push({ t: 'field', v: m[1] });
    else if ((m = rest.match(/^\$(__loc__|[A-Za-z_]\w*)/))) tokens.push({ t: 'var', v: m[1] });
    else if ((m = rest.match(/^@[A-Za-z_]\w*/))) tokens.push({ t: 'format', v: m[0] });
    else if ((m = rest.match(/^(\d+\.?\d*([eE][+-]?\d+)?|\.\d+)/))) tokens.push({ t: 'num', v: Number(m[0]) });
    else if ((m = rest.match(/^[A-Za-z_]\w*(::[A-Za-z_]\w*)*/))) {
      tokens.push({ t: JQ_KEYWORDS.has(m[0]) ? m[0] : 'ident', v: m[0] });
    } else if ((m = rest.match(/^(\?\/\/|\/\/=|\|=|\+=|-=|\*=|\/=|%=|==|!=|<=|>=|\/\/|[|,+\-*/%=<>()[\]{}:;?.])/))) {
      tokens.push({ t: m[0] });
    } else throw new Error(`can't read ${JSON.stringify(rest.slice(0, 10))}`);
    i += m[0].length;
  }
  if (untilClose) throw new Error('a string interpolation has no closing )');
  return { tokens, end: i };
}

function jqParse(tokens) {
  let p = 0;
  const peek = (o = 0) => tokens[p + o]?.t;
  const take = (t) => {
    if (peek() !== t) throw new Error(`expected ${t}, found ${peek() ?? 'the end'}`);
    return tokens[p++];
  };
  const unsupported = (what) => {
    throw new Error(`check.mjs doesn't follow ${what}; teach it`);
  };

  function pipe() {
    if (peek() === 'def') {
      p++;
      const name = take('ident').v;
      const params = [];
      if (peek() === '(') {
        p++;
        for (;;) {
          if (peek() === 'var') params.push({ name: tokens[p++].v, isVar: true });
          else params.push({ name: take('ident').v, isVar: false });
          if (peek() !== ';') break;
          p++;
        }
        take(')');
      }
      take(':');
      const body = pipe();
      take(';');
      return { t: 'def', name, params, body, rest: pipe() };
    }
    // Term as $name | body
    const save = p;
    let src = null;
    try {
      src = postfix();
    } catch {
      // not a term: an expression
    }
    if (src && peek() === 'as') {
      p++;
      if (peek() !== 'var') unsupported('destructuring in `as`');
      const name = tokens[p++].v;
      take('|');
      return { t: 'as', src, name, body: pipe() };
    }
    p = save;
    const l = comma();
    if (peek() !== '|') return l;
    p++;
    return { t: 'pipe', l, r: pipe() };
  }
  function comma() {
    let l = alt();
    while (peek() === ',') {
      p++;
      l = { t: 'comma', l, r: alt() };
    }
    return l;
  }
  function alt() {
    const l = or();
    if (['=', '|=', '+=', '-=', '*=', '/=', '%=', '//=', '?//'].includes(peek())) unsupported(`the ${peek()} operator`);
    if (peek() !== '//') return l;
    p++;
    return { t: 'alt', l, r: alt() };
  }
  const binary = (next, ops) => () => {
    let l = next();
    while (ops.includes(peek())) {
      const op = tokens[p++].t;
      l = { t: 'bin', op, l, r: next() };
    }
    return l;
  };
  function neg() {
    if (peek() !== '-') return postfix();
    p++;
    return { t: 'neg', of: neg() };
  }
  const mul = binary(neg, ['*', '/', '%']);
  const add = binary(mul, ['+', '-']);
  const cmp = binary(add, ['==', '!=', '<', '<=', '>', '>=']);
  const and = binary(cmp, ['and']);
  const or = binary(and, ['or']);

  function postfix() {
    let e = primary();
    for (;;) {
      if (peek() === 'field') e = { t: 'field', of: e, name: tokens[p++].v };
      else if (peek() === '.' && peek(1) === '[') p++;
      else if (peek() === '.' && peek(1) === 'str') unsupported('."name" paths');
      else if (peek() === '[') e = bracket(e);
      else if (peek() === '?') {
        p++;
        e = { t: 'opt', of: e };
      } else return e;
    }
  }
  function bracket(of) {
    take('[');
    if (peek() === ']') {
      p++;
      return { t: 'iter', of };
    }
    const idx = pipe();
    if (peek() === ':') unsupported('slices');
    take(']');
    return { t: 'index', of, idx };
  }
  function primary() {
    const tok = tokens[p];
    switch (peek()) {
      case 'num':
        p++;
        return { t: 'lit', v: tok.v };
      case 'str': {
        p++;
        const asts = tok.parts.filter((x) => typeof x !== 'string').map((ts) => jqParse(ts));
        const text = tok.parts.length === 0 ? '' : tok.parts.length === 1 && typeof tok.parts[0] === 'string' ? tok.parts[0] : undefined;
        // "\(...)" alone, with no text around it: the string is that value's.
        const bare = tok.parts.length === 1 && typeof tok.parts[0] !== 'string';
        return { t: 'str', parts: asts, text, bare };
      }
      case 'format': {
        p++;
        // @text "...", @sh "..." and the like: the reads inside the string
        // still run, so the string is followed like any other. Its text is
        // the format's output, not the literal, so it names no key.
        if (peek() === 'str') return { ...primary(), text: undefined, format: tok.v };
        return { t: 'format', v: tok.v };
      }
      case '.':
        p++;
        return peek() === '[' ? bracket({ t: 'identity' }) : { t: 'identity' };
      case '..':
        p++;
        return { t: 'recurse' };
      case 'field':
        p++;
        return { t: 'field', of: { t: 'identity' }, name: tok.v };
      case 'var':
        p++;
        return { t: 'var', name: tok.v };
      case '(': {
        p++;
        const e = pipe();
        take(')');
        return e;
      }
      case '[': {
        p++;
        if (peek() === ']') {
          p++;
          return { t: 'array', of: null };
        }
        const e = pipe();
        take(']');
        return { t: 'array', of: e };
      }
      case '{':
        return object();
      case 'if': {
        p++;
        const branches = [];
        do {
          p += branches.length ? 1 : 0;
          const cond = pipe();
          take('then');
          branches.push({ cond, then: pipe() });
        } while (peek() === 'elif');
        let otherwise = null;
        if (peek() === 'else') {
          p++;
          otherwise = pipe();
        }
        take('end');
        return { t: 'if', branches, otherwise };
      }
      case 'try': {
        p++;
        const body = postfix();
        let handler = null;
        if (peek() === 'catch') {
          p++;
          handler = postfix();
        }
        return { t: 'try', body, handler };
      }
      case 'ident': {
        p++;
        const args = [];
        if (peek() === '(') {
          p++;
          for (;;) {
            args.push(pipe());
            if (peek() !== ';') break;
            p++;
          }
          take(')');
        }
        return { t: 'call', name: tok.v, args };
      }
      case 'reduce':
      case 'foreach':
      case 'label':
      case 'import':
      case 'include':
        return unsupported(peek());
      default:
        throw new Error(`unexpected ${peek() ?? 'end of program'}`);
    }
  }
  function object() {
    take('{');
    const entries = [];
    while (peek() !== '}') {
      let key = null;
      let value;
      if (peek() === 'var') value = { t: 'var', name: tokens[p++].v };
      else {
        if (peek() === '(') {
          p++;
          key = pipe();
          take(')');
        } else if (peek() === 'str') key = primary();
        else p++; // a name, keywords included
        take(':');
        value = alt();
        while (peek() === '|') {
          p++;
          value = { t: 'pipe', l: value, r: alt() };
        }
      }
      entries.push({ key, value });
      if (peek() !== ',') break;
      p++;
    }
    take('}');
    return { t: 'object', entries };
  }

  const ast = pipe();
  if (p !== tokens.length) throw new Error(`unexpected ${peek()}`);
  return ast;
}

// --- jq: what each read reads from -----------------------------------------------------------
const SCALAR_RESULT = new Set([
  'not', 'length', 'utf8bytelength', 'type', 'tonumber', 'keys', 'keys_unsorted',
  'test', 'startswith', 'endswith', 'contains', 'inside', 'any', 'all', 'floor', 'sqrt', 'now',
  'todate', 'fromdate', 'fromdateiso8601', 'todateiso8601',
  'isinfinite', 'isnan', 'isnormal', 'infinite', 'nan', 'true', 'false', 'null', 'env',
]);
const SAME_TYPE = new Set([
  'select', 'sort', 'sort_by', 'unique', 'unique_by', 'reverse', 'objects', 'arrays', 'booleans',
  'iterables', 'scalars', 'nulls', 'numbers', 'strings', 'values',
]);
const ELEMENT = new Set(['first', 'last', 'min', 'max', 'min_by', 'max_by']);
// Builtins that edit a string and keep the rest of it: what fromjson finds in
// it afterwards is still what the string held. That holds for a leaf of the
// answer too, as it does under tostring, so a JSON field such as
// ChangeEvent.data keeps its JSON_FIELDS check through them. ltrimstr and
// rtrimstr give back a value that isn't a string as it was.
const STRING_EDIT = new Set(['ltrimstr', 'rtrimstr', 'ascii_downcase', 'ascii_upcase']);

// The type of a value turned into a string: by tojson (asJson), or by
// tostring, @text or "\(...)", which leave a string as it is. A leaf of the
// answer may be a string, so tostring keeps it, and fromjson of it then
// works as it does on the leaf itself.
function toText(t, asJson) {
  return union(
    members(t).map((m) => {
      if (m.k === 'free' || m.k === 'unknown') return m;
      if (!asJson && (m.k === 'scalar' || m.k === 'text')) return m;
      return text(m);
    }),
  );
}

// A string that holds part of the answer in a form fromjson can't undo: with
// other text around it, joined, split, run through @base64 or another format,
// or taken apart into code points and put back. What fromjson makes of it
// can't be placed, so a read after that fails the check. made(from) says what
// the string is, for the report.
function mixedText(types, made) {
  const from = types.flatMap(members).filter((t) => t.k !== 'free');
  if (!from.length) return free;
  if (from.every((t) => t.k === 'unknown' && t.reported)) return reported;
  // A string that was mixed already says how it was made.
  const named = (t) => (t.k === 'text' && t.of.k === 'unknown' && t.of.why ? t.of.why : t.k === 'unknown' && t.why ? t.why : typeKey(t));
  return text(unknown(made(from.map(named).join(', '))));
}
// The same, as a list of the pieces (split, explode), or free when nothing in
// it comes from the answer.
function mixedPieces(input, made) {
  const piece = mixedText([input], made);
  return piece.k === 'free' ? free : list(piece);
}

function describe(t) {
  switch (t.k) {
    case 'obj':
      return t.node.label;
    case 'json':
      return `the JSON in ${t.key}`;
    case 'list':
      return `a list of ${describe(t.of)}`;
    case 'tuple':
      return "jq -s's list of inputs";
    default:
      return typeKey(t);
  }
}
// Whether .. would go into an object of the answer or the JSON in a field.
function holdsFields(t) {
  switch (t.k) {
    case 'obj':
    case 'json':
      return true;
    case 'list':
      return holdsFields(t.of);
    case 'tuple':
    case 'union':
      return t.items.some(holdsFields);
    default:
      return false;
  }
}

// Returns eval(ast, input, env): the type of what ast outputs for an input of
// that type. It reports each read on the way that the query doesn't select, or
// that it can't place.
function makeEval(report) {
  function read(t, name) {
    switch (t.k) {
      case 'obj': {
        const f = t.node.fields.get(name);
        if (f) {
          if (report.marking) f.read = true;
          return f.type;
        }
        report(`script: reads .${name} on ${t.node.label}, which ${t.node.own ? "check.mjs doesn't know there" : "the query doesn't select"}`);
        return reported;
      }
      case 'json': {
        if (name in (JSON_FIELDS[t.key] ?? {})) {
          if (report.marking) report.jsonRead.add(`${t.key}.${name}`);
          return free;
        }
        report(`script: reads .${name} on the JSON in ${t.key}, which JSON_FIELDS doesn't list`);
        return reported;
      }
      case 'free':
        return free;
      case 'union':
        return union(t.items.map((x) => read(x, name)));
      case 'list':
        report(`script: reads .${name} on a list`);
        return reported;
      case 'scalar':
        report(`script: reads .${name} on ${t.key}, which holds no fields`);
        return reported;
      case 'tuple':
        report(`script: reads .${name} on jq -s's list of inputs`);
        return reported;
      case 'text':
        report(`script: reads .${name} on a string made from ${typeKey(t.of)}, which needs fromjson first`);
        return reported;
      default:
        if (!t.reported) report(`script: can't tell what .${name} is read from (${t.why}), so check.mjs can't check it`);
        return reported;
    }
  }
  // The elements of t, as .[], .[0], map, join and the like take them; via
  // says which, for the report. On an object of the answer, or the JSON in a
  // field, they are the values of fields the check can't name, so that fails
  // here rather than pass unchecked.
  function element(t, at, via) {
    switch (t.k) {
      case 'list':
        return t.of;
      case 'tuple':
        return at === undefined ? union(t.items) : (t.items[at] ?? free);
      case 'free':
        return free;
      case 'union':
        return union(t.items.map((x) => element(x, at, via)));
      case 'unknown':
        return t;
      case 'obj':
      case 'json':
        report(`script: ${via} ${describe(t)}, which reads fields check.mjs can't name, so it can't check it`);
        return reported;
      case 'scalar':
        report(`script: ${via} ${t.key}, which holds no elements`);
        return reported;
      case 'text':
        report(`script: ${via} a string made from ${typeKey(t.of)}, which needs fromjson first`);
        return reported;
      default:
        return unknown(`an element of ${typeKey(t)}`);
    }
  }
  function arith(op, l, r) {
    const all = [...members(l), ...members(r)];
    const unknowns = all.filter((t) => t.k === 'unknown');
    // A read already reported is the cause: say nothing more about what follows from it.
    if (unknowns.length) return unknowns.every((t) => t.reported) ? reported : unknown(`the result of ${op}`);
    const lists = all.filter((t) => t.k === 'list');
    const others = all.filter((t) => t.k !== 'list' && t.k !== 'free');
    if (others.length) return unknown(`${op} on ${others.map(typeKey).join(', ')}`);
    if (!lists.length) return free;
    if (op === '-') return union(members(l).filter((t) => t.k === 'list'));
    return list(union(lists.map((t) => t.of)));
  }

  function call(ast, input, env) {
    const key = `${ast.name}/${ast.args.length}`;
    const fn = env.funcs.get(key);
    if (fn) {
      if (fn.active > 8) return unknown(`${ast.name} calling itself`);
      const vars = new Map(fn.env.vars);
      const funcs = new Map(fn.env.funcs).set(key, fn);
      fn.params.forEach((param, k) => {
        if (param.isVar) {
          const t = ev(ast.args[k], input, env);
          vars.set(param.name, t);
          funcs.set(`${param.name}/0`, { params: [], body: { t: 'var', name: param.name }, env: { vars, funcs }, active: 0 });
        } else {
          funcs.set(`${param.name}/0`, { params: [], body: ast.args[k], env, active: 0 });
        }
      });
      fn.active++;
      try {
        return ev(fn.body, input, { vars, funcs });
      } finally {
        fn.active--;
      }
    }
    const { name, args } = ast;
    if (name === 'empty' || name === 'error') {
      for (const a of args) ev(a, input, env);
      return union([]);
    }
    if (name === 'map' || name === 'map_values') {
      return union(
        members(input).map((t) => {
          if (t.k === 'free') return (ev(args[0], free, env), free);
          if (t.k === 'list') return list(ev(args[0], t.of, env));
          if (t.k === 'unknown') {
            ev(args[0], unknown(`an element in ${name}`), env);
            return unknown(`the result of ${name}`);
          }
          // element() reports an object of the answer, a leaf or a string;
          // jq -s's list of inputs it takes apart, and map of it is a list of
          // what f makes of any of them.
          const each = element(t, undefined, `calls ${name} on`);
          const out = ev(args[0], each, env);
          return each === reported ? reported : list(out);
        }),
      );
    }
    if (name === 'fromjson') {
      return union(
        members(input).map((t) => {
          if (t.k === 'scalar' && JSON_FIELDS[t.key]) return { k: 'json', key: t.key };
          // A string made with tojson or tostring parses back into what it
          // was made from, so the reads after it are checked against that.
          if (t.k === 'text') return t.of;
          if (t.k === 'unknown') return t;
          // A string jq built from no part of the answer, such as the "" in
          // (.data // "" | fromjson?), holds nothing of the answer.
          return t.k === 'free' ? free : unknown(`fromjson of ${typeKey(t)}`);
        }),
      );
    }
    if ((name === 'tojson' || name === 'tostring') && args.length === 0) return toText(input, name === 'tojson');
    if (STRING_EDIT.has(name)) {
      for (const a of args) ev(a, input, env);
      // ltrimstr and rtrimstr give back any other value unchanged, so an
      // object of the answer is still that object.
      return input;
    }
    if (name === 'has' && args.length === 1) {
      // has("name") on an object reads that field: it must be one the query
      // selects. On a list it takes an index, which reads no field.
      ev(args[0], input, env);
      const key = args[0].t === 'str' ? args[0].text : undefined;
      for (const t of members(input)) {
        if (t.k === 'list' || t.k === 'tuple' || t.k === 'free') continue;
        if (key !== undefined) read(t, key);
        else if (!t.reported) report(`script: has() on ${typeKey(t)} takes a name check.mjs can't read, so it can't check it`);
      }
      return free;
    }
    // Builtins that join strings, or take one apart, keep what the strings
    // held, so fromjson of what they give could find the answer again.
    if ((name === 'join' && args.length === 1) || (name === 'implode' && args.length === 0)) {
      const parts = [element(input, undefined, `calls ${name} on`), ...args.map((a) => ev(a, input, env))];
      return mixedText(parts, (from) => `a string ${name} made from ${from}`);
    }
    if (name === 'split' && (args.length === 1 || args.length === 2)) {
      for (const a of args) ev(a, input, env);
      return mixedPieces(input, (from) => `a piece split from ${from}`);
    }
    if (name === 'explode' && args.length === 0) {
      return mixedPieces(input, (from) => `a code point of ${from}`);
    }
    if (SCALAR_RESULT.has(name)) {
      for (const a of args) ev(a, input, env);
      return free;
    }
    if (SAME_TYPE.has(name)) {
      for (const a of args) ev(a, name.endsWith('_by') ? element(input, undefined, `calls ${name} on`) : input, env);
      return input;
    }
    // first(f) and last(f) run f on their input and take its first or last
    // output; first and last take an element of it.
    if ((name === 'first' || name === 'last') && args.length === 1) return ev(args[0], input, env);
    if (ELEMENT.has(name)) {
      const each = element(input, undefined, `calls ${name} on`);
      for (const a of args) ev(a, each, env);
      return each;
    }
    // A builtin the check doesn't know, such as getpath or to_entries, may read
    // fields it can't see, and its result may be printed with no read after
    // it: fail rather than pass it unchecked.
    report(`script: jq calls ${key}, which check.mjs doesn't know; teach it`);
    for (const a of args) ev(a, reported, env);
    return reported;
  }

  function ev(ast, input, env) {
    switch (ast.t) {
      case 'identity':
        return input;
      case 'recurse':
        // .. goes into every field, as .[] does at each level.
        if (holdsFields(input)) {
          report(`script: recurses with .. into ${describe(input)}, which reads fields check.mjs can't name, so it can't check it`);
          return reported;
        }
        return unknown('..');
      case 'lit':
        return free;
      case 'str': {
        // Each "\(...)" puts its value in the string as tostring does, or
        // as tojson does under @json. Under another format, such as @base64,
        // each value goes in encoded, which its decoder, such as @base64d,
        // undoes: fromjson of that can't be placed.
        const asJson = ast.format === '@json';
        const parts = ast.parts.map((part) => ev(part, input, env));
        if (ast.format && !asJson && ast.format !== '@text') {
          return mixedText(parts, (from) => `a string ${ast.format} made from ${from}`);
        }
        const held = parts.map((t) => toText(t, asJson));
        if (ast.bare) return held[0];
        // Text around a value of the answer: what fromjson would make of it
        // can't be placed.
        return mixedText(held, (from) => `a string made from ${from} and other text`);
      }
      case 'format':
        if (ast.v === '@json' || ast.v === '@text') return toText(input, ast.v === '@json');
        // @base64, @uri, @csv and the like, and the decoders that undo them,
        // such as @base64d: the string still holds what went in.
        return mixedText([input], (from) => `a string ${ast.v} made from ${from}`);
      case 'var':
        if (ast.name === '__loc__' || ast.name === 'ENV') return free;
        if (env.vars.has(ast.name)) return env.vars.get(ast.name);
        report(`script: jq reads $${ast.name}, which isn't bound`);
        return reported;
      case 'field':
        return read(ev(ast.of, input, env), ast.name);
      case 'opt':
        return ev(ast.of, input, env);
      case 'iter':
        return element(ev(ast.of, input, env), undefined, 'iterates with .[] over');
      case 'index': {
        const of = ev(ast.of, input, env);
        ev(ast.idx, input, env);
        if (ast.idx.t === 'lit' && Number.isInteger(ast.idx.v)) return element(of, ast.idx.v, `takes .[${ast.idx.v}] of`);
        if (ast.idx.t === 'str' && ast.idx.text !== undefined) return read(of, ast.idx.text);
        // A key that isn't a literal, such as .[$f]: on an object of the
        // answer it reads a field the check can't name, so it fails here
        // rather than only when something is read from what it gives.
        return union(
          members(of).map((t) => {
            if (t.k === 'free') return free;
            if (t.k === 'list') return t.of;
            if (t.k === 'obj' || t.k === 'json') {
              const what = t.k === 'obj' ? t.node.label : `the JSON in ${t.key}`;
              report(`script: indexes ${what} with a key check.mjs can't read, so it can't check it`);
              return reported;
            }
            if (t.k === 'unknown') return t;
            return unknown(`an index into ${typeKey(t)} the check can't work out`);
          }),
        );
      }
      case 'array':
        return list(ast.of ? ev(ast.of, input, env) : union([]));
      case 'object':
        for (const { key, value } of ast.entries) {
          if (key) ev(key, input, env);
          ev(value, input, env);
        }
        return free;
      case 'pipe':
        return ev(ast.r, ev(ast.l, input, env), env);
      case 'comma':
      case 'alt':
        return union([ev(ast.l, input, env), ev(ast.r, input, env)]);
      case 'bin': {
        const l = ev(ast.l, input, env);
        const r = ev(ast.r, input, env);
        return ['+', '-', '*', '/', '%'].includes(ast.op) ? arith(ast.op, l, r) : free;
      }
      case 'neg':
        ev(ast.of, input, env);
        return free;
      case 'if': {
        const outs = ast.branches.map((b) => (ev(b.cond, input, env), ev(b.then, input, env)));
        outs.push(ast.otherwise ? ev(ast.otherwise, input, env) : input);
        return union(outs);
      }
      case 'try':
        return union([ev(ast.body, input, env), ...(ast.handler ? [ev(ast.handler, free, env)] : [])]);
      case 'as': {
        const vars = new Map(env.vars).set(ast.name, ev(ast.src, input, env));
        return ev(ast.body, input, { vars, funcs: env.funcs });
      }
      case 'def': {
        const funcs = new Map(env.funcs);
        funcs.set(`${ast.name}/${ast.params.length}`, {
          params: ast.params,
          body: ast.body,
          env: { vars: env.vars, funcs },
          active: 0,
        });
        return ev(ast.rest, input, { vars: env.vars, funcs });
      }
      case 'call':
        return call(ast, input, env);
      default:
        return unknown(ast.t);
    }
  }
  return ev;
}

// --- the whole check, on one script ----------------------------------------------------------
function analyze(script) {
  const problems = [];
  const queries = [...script.matchAll(/^QUERY='([^']*)'$/gm)].map((m) => m[1]);
  if (queries.length !== 1) return [`script: expected one QUERY='...' line, found ${queries.length}`];
  let document;
  try {
    document = parse(queries[0]);
  } catch (error) {
    return [`query: ${error.message}`];
  }
  for (const error of validate(schema, document)) problems.push(`query: ${error.message}`);
  const operation = document.definitions.find((d) => d.kind === Kind.OPERATION_DEFINITION);
  const data = selectionNode("the answer's data", schema.getQueryType(), operation.selectionSet, problems);
  const answer = { k: 'obj', node: envelope(data) };

  // Each jq call, and each shell assignment, NAME=value.
  const pipelines = scanShell(script);
  const calls = [];
  const assigns = new Map();
  for (const pipeline of pipelines) {
    pipeline.cmds.forEach((cmd, k) => {
      cmd.jq = jqCall(cmd, pipeline.cmds[k - 1], script);
      if (cmd.jq?.problem) {
        problems.push(cmd.jq.problem);
        cmd.jq = null;
      }
      if (cmd.jq) calls.push(cmd.jq);
      for (const w of commandOf(cmd).assigns) assigns.set(w.assign, [...(assigns.get(w.assign) ?? []), w]);
    });
  }
  const asts = new Map();
  for (const call of calls) {
    if (call.unknownFlag) problems.push(`script: check.mjs doesn't know jq's ${call.unknownFlag} (the jq on line ${call.line})`);
    if (call.files > 0) problems.push(`script: the jq on line ${call.line} reads a file, which check.mjs doesn't follow`);
    if (call.program === undefined) {
      problems.push(`script: check.mjs can't read the program of the jq on line ${call.line}`);
      continue;
    }
    try {
      asts.set(call, jqParse(jqTokens(call.program).tokens));
    } catch (error) {
      problems.push(`script: the jq on line ${call.line}: ${error.message}`);
    }
  }

  // What a shell word holds, and what a jq call outputs, given what each
  // variable holds.
  function wordType(w, types, report) {
    if (w?.var) {
      if (types.has(w.var)) return types.get(w.var);
      // A variable still being worked out holds nothing yet.
      return assigns.has(w.var) ? union([]) : unknown(`$${w.var}, which the shell doesn't fill from jq`);
    }
    if (w?.sub) {
      const last = w.sub.cmds.at(-1);
      return last.jq ? run(last.jq, types, report.silent) : unknown(`what ${commandOf(last).name} outputs`);
    }
    if (w?.lit !== undefined) return free;
    return unknown(`the shell word ${w?.raw}`);
  }
  function run(call, types, report) {
    const ast = asts.get(call);
    if (!ast) return unknown(`the jq on line ${call.line}`);
    const vars = new Map();
    for (const v of call.vars) vars.set(v.name, v.json ? wordType(v.word, types, report) : free);
    let input;
    if (call.flags.includes('n') || call.flags.includes('R')) input = free;
    else {
      const prev = call.prev && commandOf(call.prev);
      const format = prev?.args[0]?.lit ?? '';
      const docs = prev?.args.slice(1) ?? [];
      if (prev?.name === 'printf' && /^(%s(\\n)?)+$/.test(format) && format.split('%s').length - 1 === docs.length) {
        const each = docs.map((w) => wordType(w, types, report));
        input = call.flags.includes('s') ? { k: 'tuple', items: each } : union(each);
      } else {
        input = unknown(`the input of the jq on line ${call.line}`);
        if (call.flags.includes('s')) input = list(input);
      }
    }
    return makeEval(report)(ast, input, { vars, funcs: new Map() });
  }

  // What each variable holds, worked out until nothing changes, then each jq
  // program checked once with that.
  const silent = () => {};
  silent.silent = silent;
  const seeds = () => new Map(Object.entries(SHELL_INPUTS).map(([name, kind]) => [name, kind === 'answer' ? answer : free]));
  let types = seeds();
  for (let round = 0; round < 10; round++) {
    const next = seeds();
    for (const [name, words] of assigns) {
      if (next.has(name)) continue;
      const outs = words
        .filter((w) => !/^(""|'')?$/.test(w.value)) // emptied: holds no document
        .map((w) => (w.sub || w.lit !== undefined ? wordType(w, types, silent) : unknown(`$${name}, filled by ${w.value}`)));
      if (outs.length) next.set(name, union(outs));
    }
    const same = next.size === types.size && [...next].every(([k, t]) => typeKey(types.get(k) ?? free) === typeKey(t));
    types = next;
    if (same) break;
  }

  const report = (message) => problems.push(message);
  Object.assign(report, { marking: true, jsonRead: new Set(), silent });
  for (const call of calls) {
    const before = problems.length;
    run(call, types, report);
    for (let k = before; k < problems.length; k++) problems[k] += ` (the jq on line ${call.line})`;
  }
  problems.push(...unread(data));
  for (const [key, fields] of Object.entries(JSON_FIELDS)) {
    for (const name of Object.keys(fields)) {
      if (!report.jsonRead.has(`${key}.${name}`)) {
        problems.push(`check.mjs: JSON_FIELDS lists ${name} in ${key}, which the script never reads`);
      }
    }
  }
  return [...new Set(problems)];
}

// --- run it, and check that it catches what it is for ------------------------------------------
const script = readFileSync(scriptPath, 'utf8');
const problems = analyze(script);
for (const problem of problems) console.error(problem);

// Each edit to the script has to fail the check, with a problem that says so.
const mutations = [
  ['reads .hasMoreEvents', /\.hasMore\b/, '.hasMoreEvents', 'reads .hasMoreEvents on changes,'],
  ["doesn't select cursor on events", /events \{ cursor /, 'events { ', 'reads .cursor on changes.events,'],
  ["doesn't select cursor on the change feed", /\} cursor hasMore/, '} hasMore', 'reads .cursor on changes,'],
  ['reads a field through a jq variable', /\$c\.decisionId\b/, '$c.decisionKey', 'reads .decisionKey on changes.events,'],
  ['stops reading missedEvents', /jq -r \.missedEvents\b/, 'jq -r .hasMore', 'selects changes.missedEvents, which the script never reads'],
  ['misreads a field inside @text "..."', /\| "event \\\(\.cursor\) \\\(\.event\) \\\(\.occurredAt\)/, '| @text "event \\(.cursor) \\(.event) \\(.occuredAt)', 'reads .occuredAt on changes.events,'],
  ['reads the cursor with getpath', /jq -r \.cursor\)/g, `jq -r 'getpath(["nextCursor"])')`, 'jq calls getpath/1, which check.mjs doesn\'t know'],
  ['tests a field with has', /\\\(\.decisionId \/\/ "-"\)/, '\\(if has("decisionKey") then .decisionId else "-" end)', 'reads .decisionKey on changes.events,'],
  ['reads the cursor by a key in a jq variable', /jq -r \.cursor\)/g, `jq -r --arg f nextCursor '.[$f]')`, "indexes changes with a key check.mjs can't read"],
  ['reads a JSON field by a key in a jq variable', /\| objects \| \.authorLabel\)/, '| objects | .[$skip])', "indexes the JSON in ChangeEvent.data with a key check.mjs can't read"],
  ['reads the cursor through tojson and fromjson', /jq -r \.cursor\)/g, `jq -r 'tojson | fromjson | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['reads the cursor through tostring and fromjson', /jq -r \.cursor\)/g, `jq -r 'tostring | fromjson | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['reads the cursor through @json and fromjson', /jq -r \.cursor\)/g, `jq -r '@json | fromjson | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['reads the cursor through "\\(.)" and fromjson', /jq -r \.cursor\)/g, `jq -r '"\\(.)" | fromjson | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['reads the cursor through an edited tojson', /jq -r \.cursor\)/g, `jq -r 'tojson | ascii_downcase | fromjson | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['misreads the comment JSON through ltrimstr', /\(\.data \/\/ "" \| fromjson\? \/\/ \{\}\) \| objects \| \.authorLabel\)/, '(.data // "" | ltrimstr("") | fromjson? // {}) | objects | .authorLabl)', 'reads .authorLabl on the JSON in ChangeEvent.data,'],
  ['misreads the comment JSON through ascii_downcase', /\(\.data \/\/ "" \| fromjson\? \/\/ \{\}\) \| objects \| \.authorLabel\)/, '(.data // "" | ascii_downcase | fromjson? // {}) | objects | .authorlabel)', 'reads .authorlabel on the JSON in ChangeEvent.data,'],
  ['reads the cursor through JSON wrapped in other text', /jq -r \.cursor\)/g, `jq -r '"[\\(tojson)]" | fromjson | .[0].cursor')`, "can't tell what .cursor is read from"],
  ['reads a field of the change feed through .[]', /jq -r \.cursor\)/g, `jq -r '[.[]] | .[1]')`, 'iterates with .[] over changes,'],
  ['reads a field of the comment JSON through .[]', /\| objects \| \.authorLabel\)/, '| objects | [.[]] | .[0])', 'iterates with .[] over the JSON in ChangeEvent.data,'],
  ['reads a field of the change feed through map', /jq -r \.cursor\)/g, `jq -r 'map(.) | .[1]')`, 'calls map on changes,'],
  ['reads a field of the change feed through join', /jq -r \.cursor\)/g, `jq -r 'join(" ")')`, 'calls join on changes,'],
  ['reads a field of the change feed through first', /jq -r \.cursor\)/g, `jq -r first)`, 'calls first on changes,'],
  ['reads a field of the change feed through .[0]', /jq -r \.cursor\)/g, `jq -r '.[0]')`, 'takes .[0] of changes,'],
  ['reads a field of the change feed through ..', /jq -r \.cursor\)/g, `jq -r '[..] | .[2]')`, 'recurses with .. into changes,'],
  ['reads the cursor through @base64 and @base64d', /jq -r \.cursor\)/g, `jq -r '@base64 | @base64d | fromjson | .nextCursor')`, "can't tell what .nextCursor is read from"],
  ['reads the cursor through @base64 "..." and @base64d', /jq -r \.cursor\)/g, `jq -r '@base64 "\\(tojson)" | @base64d | fromjson | .nextCursor')`, "can't tell what .nextCursor is read from"],
  ['reads the cursor through join', /jq -r \.cursor\)/g, `jq -r '[tojson] | join("") | fromjson | .x')`, "can't tell what .x is read from"],
  ['reads the cursor through explode and implode', /jq -r \.cursor\)/g, `jq -r 'tojson | explode | implode | fromjson | .nextCursor')`, "can't tell what .nextCursor is read from"],
  ['reads the cursor through split and join', /jq -r \.cursor\)/g, `jq -r 'tojson | split(",") | join(",") | fromjson | .nextCursor')`, "can't tell what .nextCursor is read from"],
  ['reads a field of jq -s input through map', /jq -cs '\.\[0\] \+ \(\.\[1\]\.events \/\/ \[\]\)'/, `jq -cs '(map(.) | .[1].nextCursor) as $n | .[0] + (.[1].events // [])'`, 'reads .nextCursor on changes,'],
  ['reads a field of jq -s input through map_values', /jq -cs '\.\[0\] \+ \(\.\[1\]\.events \/\/ \[\]\)'/, `jq -cs '(map_values(.) | .[1].nextCursor) as $n | .[0] + (.[1].events // [])'`, 'reads .nextCursor on changes,'],
  ['reads the cursor through first(f)', /jq -r \.cursor\)/g, `jq -r 'first(.events[] | .cursr)')`, 'reads .cursr on changes.events,'],
  ['reads the cursor through last(f)', /jq -r \.cursor\)/g, `jq -r 'last(.nextCursor)')`, 'reads .nextCursor on changes,'],
  ['reads the cursor through ltrimstr on the change feed', /jq -r \.cursor\)/g, `jq -r 'ltrimstr("") | .nextCursor')`, 'reads .nextCursor on changes,'],
  ['misreads the comment JSON through @base64d', /\(\.data \/\/ "" \| fromjson\? \/\/ \{\}\) \| objects \| \.authorLabel\)/, '(.data // "" | @base64 | @base64d | fromjson? // {}) | objects | .authorLabl)', "can't tell what .authorLabl is read from"],
];
// And each edit that reads the same fields another way has to still pass, so
// that the check doesn't fail a script that is right.
const sound = [
  ['reads the cursor through tojson and fromjson', /jq -r \.cursor\)/g, `jq -r 'tojson | fromjson | .cursor')`],
  ['reads the cursor through "\\(.)" and fromjson', /jq -r \.cursor\)/g, `jq -r '"\\(.)" | fromjson | .cursor')`],
  ['reads the cursor through tojson twice', /jq -r \.cursor\)/g, `jq -r 'tojson | tojson | fromjson | fromjson | .cursor')`],
  ['reads the comment JSON through tostring', /\(\.data \/\/ "" \| fromjson\?/, '(.data // "" | tostring | fromjson?'],
  ['reads the comment JSON through ltrimstr', /\(\.data \/\/ "" \| fromjson\?/, '(.data // "" | ltrimstr("") | fromjson?'],
  ['joins the cursor', /jq -r \.cursor\)/g, `jq -r '[.cursor] | join("")')`],
  ['encodes and decodes the cursor', /jq -r \.cursor\)/g, `jq -r '.cursor | @base64 | @base64d')`],
  ['takes the cursor apart and back', /jq -r \.cursor\)/g, `jq -r '.cursor | explode | implode | split("") | join("")')`],
  ['takes the first event cursor with first(f)', /jq -r \.cursor\)/g, `jq -r 'first(.events[] | .cursor) // .cursor')`],
  ['takes the last event cursor with last(f)', /jq -r \.cursor\)/g, `jq -r 'last(.events[] | .cursor) // .cursor')`],
  ['reads the cursor through rtrimstr on the change feed', /jq -r \.cursor\)/g, `jq -r 'rtrimstr("") | .cursor')`],
  ['iterates over the events', /jq -r \.cursor\)/g, `jq -r '([.events[] | .cursor] | first) // .cursor')`],
];
let selfFailed = false;
for (const [what, pattern, replacement, want] of mutations) {
  if (!pattern.test(script)) {
    console.error(`check.mjs: the self-test for a script that ${what} finds no ${pattern} to edit; update it`);
    selfFailed = true;
    continue;
  }
  const found = analyze(script.replace(pattern, replacement));
  if (!found.some((p) => p.includes(want))) {
    console.error(`check.mjs: a script that ${what} passed the field check${found.length ? `: ${found.join('; ')}` : ''}`);
    selfFailed = true;
  }
}

for (const [what, pattern, replacement] of sound) {
  if (!pattern.test(script)) {
    console.error(`check.mjs: the self-test for a script that ${what} finds no ${pattern} to edit; update it`);
    selfFailed = true;
    continue;
  }
  const found = analyze(script.replace(pattern, replacement));
  if (found.length) {
    console.error(`check.mjs: a script that ${what} failed the field check: ${found.join('; ')}`);
    selfFailed = true;
  }
}

if (problems.length || selfFailed) process.exit(1);
console.log('orca-wait-changes.sh: its query matches the pinned Orca schema');
