/**
 * ChatGPT's rendering markup in assistant text, read as the Markdown its own Copy button gives.
 * Two kinds reach the page's data: private-use markers (U+E200 kind U+E202 field … U+E201) for
 * citations, links and entities, and "genui" tags (<box>, <Entity/>, <Cite/> …) for laid-out
 * answers. Only the tag names below are transformed. Fenced code, inline code and unknown tags
 * stay exactly as written. A scripted widget's template lines ({@body …}, {#each …}, {/each}, a line
 * that is only a bound value such as {t.name}) cannot be read as text: they go, and count as an
 * omitted widget. A marker it could not read (an unfamiliar entity shape, a broken marker) stays
 * as written and is counted as unreadable: ChatGPT's markup has changed under it.
 */

// Containers lay out blocks: their own lines go, a closing one separates what follows, and the
// content they indent goes flush left (see `flatten`).
const containers = new Set(['box', 'row', 'grid', 'grid-item', 'WritingBlock', 'radio-group']);
// Controls keep their visible label; their handlers and state are dropped with the attributes.
const inline = new Set(['text', 'caption', 'radio', 'button', 'badge']);
const decoration = new Set(['icon', 'divider', 'select', 'spacer']);
const tagNames = [
  ...containers,
  ...inline,
  ...decoration,
  'AsyncImage',
  'Entity',
  'Link',
  'Cite',
  'MemoryCite',
];
const tagPattern = new RegExp(
  `([ \\t]*)<(/?)(${tagNames.join('|')})((?:\\s+[A-Za-z_][\\w-]*(?:=(?:"[^"]*"|'[^']*'|\\{(?:[^{}]|\\{(?:[^{}]|\\{[^{}]*\\})*\\})*\\}|[^\\s"'{}<>/=\`]+))?)*)\\s*(/?)>`,
  'gu',
);
// Values may be quoted, braced or bare (`align=start`).
const attributePattern =
  /([A-Za-z_][\w-]*)(?:=(?:"([^"]*)"|'([^']*)'|\{((?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*)\}|([^\s"'{}<>/=`]+)))?/gu;
const markerPattern = /([ \t]*)\ue200([a-z_]+)((?:\ue202[^\ue200-\ue202]*)*)\ue201/gu;
const refIdPattern = /^turn\d+[a-z_]+\d+$/u;
const inlineCode = /(`+).*?(?<!`)\1(?!`)/gu;
const fenceOpen = /^[ \t]*(`{3,}|~{3,})/u;
const fenceClose = (marks) => new RegExp(`^[ \\t]*${marks}${marks[0]}*[ \\t]*$`, 'u');

function attributes(text) {
  const values = {};
  for (const [, name, double, single, braced, bare] of text.matchAll(attributePattern))
    values[name] = double ?? single ?? braced ?? bare ?? true;
  return values;
}

function link(title, url) {
  const label = typeof title === 'string' ? title.replace(/[\\[\]]/gu, '\\$&') : '';
  if (typeof url !== 'string' || !url) return label;
  const target = /[\s()<>]/u.test(url) ? `<${url.replace(/[<>\s]/gu, encodeURIComponent)}>` : url;
  return label ? `[${label}](${target})` : `<${url}>`;
}

/** Strip the common indentation of lines[start…], keeping relative indentation. */
function dedent(lines, start) {
  let common = Infinity;
  for (let index = start; index < lines.length && common > 0; index++) {
    const line = lines[index];
    if (line.trim()) common = Math.min(common, /^[ \t]*/u.exec(line)[0].length);
  }
  for (let index = start; index < lines.length; index += 1)
    lines[index] = lines[index].trim() ? lines[index].slice(common) : '';
}

/**
 * Indentation inside laid-out content is layout, not Markdown (four spaces would read as code), so
 * lines[start…] go flush left. Fenced code keeps its own indentation, relative to its fence.
 */
function flatten(lines, start) {
  let fence = null;
  let indent = 0;
  for (let index = start; index < lines.length; index += 1) {
    const line = lines[index];
    const lead = /^[ \t]*/u.exec(line)[0].length;
    if (fence) {
      lines[index] = line.slice(Math.min(lead, indent));
      if (fence.test(line)) fence = null;
      continue;
    }
    const opening = fenceOpen.exec(line);
    if (opening) {
      fence = fenceClose(opening[1]);
      indent = lead;
    }
    lines[index] = line.slice(lead);
  }
}

// Marker characters left in prose: each opening one, or one for stray closing and field marks.
// Code is kept as written on purpose, so what it shows is not counted.
function unreadableMarkers(text) {
  if (!/[\ue200-\ue202]/u.test(text)) return 0;
  let fence = null;
  let opened = 0;
  let stray = false;
  for (const line of text.split('\n')) {
    if (fence) {
      if (fence.test(line)) fence = null;
      continue;
    }
    const opening = fenceOpen.exec(line);
    if (opening) fence = fenceClose(opening[1]);
    else if (/[\ue200-\ue202]/u.test(line)) {
      const prose = line.replace(inlineCode, '');
      opened += prose.match(/\ue200/gu)?.length ?? 0;
      stray ||= /[\ue201\ue202]/u.test(prose);
    }
  }
  return opened || Number(stray);
}

/**
 * Returns the readable Markdown, the citations it found (each with its exact source text and
 * reference ids, for resolving against the message metadata), the reference ids of the images it
 * left out (their sources still count), how many inline images or widgets it had to leave out, and
 * how many markers it could not read. `mark(cite)` gives the text that stands in a citation's place.
 */
export function readableMarkdown(text, mark = () => '') {
  const cites = [];
  const images = [];
  let omitted = 0;
  let hasUISource = false;
  const marker = (match, space, kind, rest) => {
    const fields = rest.split('\ue202').slice(1);
    if (kind === 'cite' || kind === 'url') {
      const cite = {
        marker: match.slice(space.length),
        refs: fields.filter((field) => refIdPattern.test(field)),
      };
      cites.push(cite);
      const label = kind === 'url' ? (fields.find((field) => !refIdPattern.test(field)) ?? '') : '';
      const stand = mark(cite);
      return label || stand ? space + label + stand : '';
    }
    if (kind === 'entity') {
      try {
        const entity = JSON.parse(fields[0]);
        if (Array.isArray(entity) && typeof entity[1] === 'string') return space + entity[1];
      } catch {
        /* An unfamiliar entity shape stays as written. */
      }
      return match;
    }
    omitted += 1;
    return '';
  };
  let opened = 0;
  let closed = 0;
  let first = null;
  let separated = false;
  let renderedAttribute = false;
  const tag = (match, space, closing, name, attributeText, selfClosing) => {
    const values = attributes(attributeText);
    if (!['Entity', 'Cite', 'Link', 'MemoryCite'].includes(name)) hasUISource = true;
    if (containers.has(name)) {
      if (closing) {
        closed += 1;
        separated = true;
      } else if (!selfClosing) {
        opened += 1;
        first ??= name;
      }
      return space;
    }
    if (inline.has(name)) return space;
    if (name === 'divider') separated = true;
    if (decoration.has(name)) return space;
    // An answer drew on memory: no link and nothing to read, so it goes with the space before it.
    if (name === 'MemoryCite') return '';
    if (name === 'AsyncImage') {
      omitted += 1;
      if (typeof values.ref === 'string' && refIdPattern.test(values.ref)) images.push(values.ref);
      return space;
    }
    if (name === 'Entity') {
      if (typeof values.value === 'string') {
        renderedAttribute = true;
        return space + values.value;
      }
      return match;
    }
    if (name === 'Link') {
      renderedAttribute = true;
      return space + link(values.title, values.url);
    }
    // Cite
    const cite = {
      marker: match.slice(space.length),
      refs: typeof values.ref === 'string' ? values.ref.split(/[\s,]+/u).filter(Boolean) : [],
    };
    cites.push(cite);
    const stand = mark(cite);
    return stand ? space + stand : '';
  };
  // Markup inside an inline code span stays as written. A tag is matched on the whole line first, since
  // its handler may itself contain backticks; it is left alone only if it starts inside a code span.
  const outsideCode = (pattern, replace) => (text) => {
    const spans = [...text.matchAll(inlineCode)].map((code) => [
      code.index,
      code.index + code[0].length,
    ]);
    return text.replace(pattern, (...args) => {
      const at = args.at(-2);
      return spans.some(([start, end]) => at >= start && at < end) ? args[0] : replace(...args);
    });
  };
  const markers = outsideCode(markerPattern, marker);
  const tags = outsideCode(tagPattern, tag);
  const prose = (line) => tags(markers(line));

  const lines = text.split('\n');
  const output = [];
  let fence = null;
  let svgEnd = -1;
  let depth = 0;
  let region = -1;
  let writing = false;
  let changed = false;
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    if (fence) {
      output.push(line);
      if (fence.test(line)) fence = null;
      continue;
    }
    const opening = fenceOpen.exec(line);
    if (opening) {
      fence = fenceClose(opening[1]);
      output.push(line);
      continue;
    }
    // Inline SVG keeps its geometry: the whole element goes into a fenced block as written.
    const svgStart = /<svg[\s>]/u.exec(line.replace(inlineCode, (code) => ' '.repeat(code.length)));
    if (svgStart && svgEnd < index) {
      svgEnd = index;
      while (svgEnd < lines.length && !lines[svgEnd].includes('</svg>')) svgEnd++;
    }
    if (svgStart && svgEnd < lines.length) {
      const after = lines[svgEnd].slice(lines[svgEnd].indexOf('</svg>') + 6);
      const svg = lines.slice(index, svgEnd + 1);
      svg[svg.length - 1] = svg.at(-1).slice(0, svg.at(-1).indexOf('</svg>') + 6);
      svg[0] = /^[ \t]*/u.exec(line)[0] + svg[0].slice(svgStart.index);
      dedent(svg, 0);
      let longestRun = 2;
      for (const item of svg)
        for (const run of item.matchAll(/`+/gu)) longestRun = Math.max(longestRun, run[0].length);
      const marks = '`'.repeat(longestRun + 1);
      const before = prose(line.slice(0, svgStart.index));
      if (before.trim()) output.push(before.trimEnd());
      // Inside a container, keep its indentation: the container flattens it with its fence.
      const indent = region >= 0 ? /^[ \t]*/u.exec(line)[0] : '';
      output.push(indent + `${marks}svg`);
      for (const item of svg) output.push(item ? indent + item : item);
      output.push(indent + marks);
      if (after.trim()) output.push(indent + prose(after).trim());
      index = svgEnd;
      changed = true;
      continue;
    }
    // A scripted widget's template lines: directives, script blocks and lone bound values.
    if (/^[ \t]*\{[@#:/]/u.test(line)) hasUISource = true;
    if (/^[ \t]*\{[@#:/][^]*\}[ \t]*$|^[ \t]*(?:\{[^{}]*\}[ \t]*)+$/u.test(line)) {
      if (/^[ \t]*\{@/u.test(line)) omitted += 1;
      changed = true;
      continue;
    }
    opened = 0;
    closed = 0;
    first = null;
    separated = false;
    renderedAttribute = false;
    const before = cites.length + omitted;
    let result = prose(line);
    // A control whose only content was a bound value ({s}) leaves nothing to read;
    // explicit rendered attribute text (e.g. Entity/Link) is literal content, not a template binding.
    if (!renderedAttribute && result !== line && /^[ \t]*(?:\{[^{}]*\}[ \t]*)+$/u.test(result))
      result = '';
    const touched = result !== line || cites.length + omitted !== before;
    changed ||= touched;
    if (depth === 0 && opened > closed && region < 0) {
      region = output.length;
      // A writing block holds authored Markdown, whose indentation means something.
      writing = first === 'WritingBlock';
    }
    if (!touched) output.push(line);
    else if (result.trim()) output.push(result.trimEnd());
    else if (separated && output.length && output.at(-1) !== '') output.push('');
    depth = Math.max(0, depth + opened - closed);
    if (depth === 0 && region >= 0) {
      (writing ? dedent : flatten)(output, region);
      region = -1;
    }
  }
  if (region >= 0) (writing ? dedent : flatten)(output, region);
  if (!changed)
    return {
      markdown: text,
      cites,
      images,
      omitted,
      unreadable: unreadableMarkers(text),
      ...(hasUISource ? { hasUISource } : {}),
    };
  while (output.at(-1) === '') output.pop();
  const markdown = output.join('\n') + (text.endsWith('\n') ? '\n' : '');
  return {
    markdown,
    cites,
    images,
    omitted,
    unreadable: unreadableMarkers(markdown),
    ...(hasUISource ? { hasUISource } : {}),
  };
}
