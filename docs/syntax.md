# Custom syntax highlighting

## Languages

Save one JSON object per file in `~/Library/Application Support/Pre/Languages/` for all windows or in the main folder’s `.pre/languages/` for that workspace. Pre reads global files first, then workspace files, in filename order within each directory. Edits reload open buffers, including code inside Markdown fences. Language errors appear at the bottom of the workspace.

```json
{
  "id": "recipe",
  "name": "Recipe",
  "extensions": ["recipe"],
  "aliases": ["rcp"],
  "lineComments": ["//"],
  "blockComments": [{"open": "/*", "close": "*/", "nests": true}],
  "strings": [{"open": "\""}],
  "words": {"keyword": ["mix", "bake"]},
  "prefixes": {"$": "variable"}
}
```

Use the language ID, name, extension or alias after a Markdown opening fence. Use `fileNames` for exact filenames and `interpreters` for shebangs. Each takes an array of strings. A new language needs an ID and a name. To add rules to a built-in, reuse its ID, for example `{"id":"swift","words":{"keyword":["recipe"]}}`. To inherit rules under a new ID, set `extends` to the base ID and supply the new file matches.

Block comments accept a boolean `lineStart`. String rules optionally set `close`, `escape`, `multiline`, `charLiteral` and `notAfterValue`. Set `wordCharacters` or `wordStartCharacters` to a string of additional characters. The `options` object accepts booleans for `caseInsensitive`, `capitalizedTypes`, `commentAfterSpace`, `keys`, `sections` and `bangMacros`. Languages with specialized built-in scanners accept matching and name changes only.

## Themes

Save a JSON file in `~/Library/Application Support/Pre/Themes/` and select its filename under **Settings → Syntax Highlighting → Theme**. Settings remembers the filename and reports theme file errors. Editing the selected file updates open editors.

```json
{
  "colors": {
    "keyword": {"light": "#603090", "dark": "#D8A0FF"},
    "string": "green",
    "markup.link": "blue"
  }
}
```

Use six-digit RGB hex or a system color name (`text`, `secondaryLabel`, `red`, `purple`, `blue`, `teal`, `orange`, `green`). A single value applies in both appearances. An appearance pair requires both values.

Root kinds are `comment`, `string`, `number`, `keyword`, `type`, `attribute`, `diff.inserted` and `diff.deleted`. The other kinds inherit a root color unless overridden.

| Root | Inheriting kinds |
| --- | --- |
| keyword | constant, markup.tag, markup.heading, diff.header |
| type | builtin, key, markup.link |
| attribute | macro, variable, symbol, section, markup.attribute, markup.entity, markup.marker, diff.range |
| string | markup.code |

Omitted roots use the built-in palette.
