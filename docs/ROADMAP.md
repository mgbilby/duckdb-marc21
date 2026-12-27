# marc21 roadmap

marc21 version numbers follow the DuckDB release the extension is built
against: **2.0.1.2** is built for DuckDB v2.0.1 (the trailing `.2` is an
extension patch release), just as **1.5.6** was built for DuckDB v1.5.6.  A
feature listed as in source but not yet released is not in the binary that
`INSTALL marc21 FROM community` gives you today.

## Current release: 2.0.1.2

- Built and tested against DuckDB v2.0.1.
- Every function marc21 registers (C++ functions, readers and SQL macros)
  carries catalog documentation in `duckdb_functions()`: a description, a
  runnable example, categories, and real argument names in place of
  `col0, col1, ...`.  That is what the community-extensions page's "Added
  Functions" table and SQL-connected tools read.

## Shipped in 2.0.x

| feature | notes |
|---|---|
| Build against DuckDB v2.0 | `src/include/marc/compat.hpp` compiles both ways; v2.0 is the current CI target ([DUCKDB2.md](DUCKDB2.md)) |
| Multi-file readers | list arguments, `union_by_name`, `hive_partitioning`, `filename`, `allow_empty` on every file reader ([DUCKDB2.md](DUCKDB2.md) §2) |
| `COPY ... FROM` for `marc`, `marcxml`, `mrk`, `marcjson` | loading through `COPY` instead of `read_*` plus `INSERT INTO ... SELECT` |
| Top-k reconciliation with `NEAREST` joins | the `marc_nearest_*` macros in `src/macros_v2/` ([DUCKDB2.md](DUCKDB2.md) §4) |
| Scan metrics in the profiler | `marc_records_parsed`, `marc8_records`, `marc_utf8_records`, `marc_decode_errors` ([DUCKDB2.md](DUCKDB2.md) §5) |
| BibLaTeX export | `marc_biblatex(leader, fields)` — C++ in `src/core/bibtex.cpp` + `src/marc_bib.cpp` (2.0.1.2) |
| BibTeX export | `marc_bibtex(leader, fields)` — C++ in `src/core/bibtex.cpp` + `src/marc_bib.cpp` (2.0.1.2) |
| `.bib` import | `read_bib(path)` — C++ parser in `src/core/bibtex.cpp` + `src/marc_bib.cpp` (2.0.1.2) |
| FOLIO tandem macros | `marc_derive`, `marc_folio_check`, `marc_instance`, `marc_linkable`, `marc_link_check`, `marc_folio_map`, `marc_folio_match_key`, `marc_folio_match_preview`, `marc_inventory_to_marc` in `src/macros/folio.sql` |

## In source, not yet released

| feature | status | notes |
|---|---|---|
| Nested MARC-in-JSON reader | in source | `marc_readfieldsjson` / `marc_readnestedjson` over `read_marcjson` |

### BibLaTeX and BibTeX conversion

Both dialects share one `.bib` file syntax, so marc21 supports both from one
shared mapping: two export macros and one reader, not two separate
converters.  The dialects differ in what the target can hold:

- **BibLaTeX** (usually processed by Biber) reads UTF-8 directly, so marc21's
  NFC Unicode values go out unchanged.  It has native fields for what catalog
  records carry (`isbn`, `issn`, `url`, `date`, `location`) and entry types
  for most of what Leader/06-07 distinguishes.  It is the lossless target.
- **Classic BibTeX** is what most journal and publisher templates still
  require.  It has fewer entry types and fields and expects ASCII, so
  `marc_bibtex` degrades where it must: non-ASCII letters with a LaTeX form
  are escaped (`é` becomes `{\'e}`, `Ł` becomes `{\L}`), titles are
  brace-protected so styles do not lowercase proper nouns, and characters
  with no LaTeX form (most non-Latin scripts) stay UTF-8 rather than being
  dropped, which needs a Unicode-aware toolchain such as `bibtexu`.

**Export** is implemented in C++ (`src/core/bibtex.cpp` for the mapping
layer, `src/marc_bib.cpp` for the DuckDB binding), sharing one set of
helpers.  The mapping, decided and implemented:

| MARC source | BibLaTeX (`marc_biblatex`) | BibTeX (`marc_bibtex`) |
|---|---|---|
| Leader/06-07, plus 008 where theses and reports are coded | `@book`, `@periodical`, `@article` / `@inbook` for component parts, `@thesis`, `@report`, `@online`, `@dataset`, `@software`, `@music`, `@video`, `@audio`, else `@misc` | `@book`, `@article`, `@inbook`, `@phdthesis` / `@mastersthesis` (split on 502 $a), `@techreport`; `@misc` for anything else, periodicals included |
| 100/700, split by relator `$4` / `$e` (`edt` becomes the editor) | `author`, `editor` | `author`, `editor` |
| 245 `$a`, `$b`, ISBD punctuation trimmed | `title`, `subtitle` | `title` (`Title: Subtitle`, brace-protected) |
| 250 `$a` | `edition` | `edition` |
| 264 _1 (falling back to 260) `$a`, `$b`, `$c`; 008/07-10 for a clean year | `location`, `publisher`, `date` | `address`, `publisher`, `year` |
| 490 `$a`, `$v` | `series`, `number` | `series`, `number` |
| 020 / 022 through `marc_isbn13` / `marc_issn` | `isbn`, `issn` | `isbn`, `issn` |
| 856 `$u` (first only) | `url` | `url` |
| 008/35-37, through an ISO 639-2 to babel language-name table | `langid` | `language` |
| 650 `$a` | `keywords` | `keywords` |
| citation key | the 001, sanitized to `.bib` key characters — decided: stable round-trip identity beats surname-plus-year | same rule in both |

**Import** is `read_bib(path)`, implemented as a C++ table function in
`src/core/bibtex.cpp` (parser) and `src/marc_bib.cpp` (DuckDB binding).
It handles the subset of `.bib` syntax the exports emit and hand-written
files typically use — one field per line, braced (nested braces survive),
quoted or bare values, ` # ` concatenation, `@comment`/`@preamble`/`@string`
skipped, LaTeX escapes decoded back to Unicode, and one layer of protection
braces unwrapped, so export and import are exact inverses and
`MARC -> .bib -> MARC` round-trips in both dialects.  One reader covers both
dialects' field names (`year` or `date`, `address` or `location`, `langid`
or `language`).

Still planned, in rough priority order:

- export coverage gaps to revisit: corporate and meeting names
  (110/111/710/711), 1XX/7XX `$b`/`$c`/`$d`/`$q`, subject subdivisions
  beyond 650 `$a`, and further 856 `$u` values;
- `.bib` parser enhancements: `@string` expansion, multi-line field
  values, `crossref` resolution;
- a `.bib` task bundle in `examples/tasks/`.

For exotic `.bib` input beyond the supported subset, the
[XSLT crosswalks](XSLT.md) give an indirect path.  `MARC=>RIS`
produces RIS, and `marc_mods_xml` produces MODS, which bibutils `xml2bib`
converts to `.bib`.  The other direction is bibutils `bib2xml` to MODS, the
`MODS=>MARC` stylesheet, then `read_marcxml`.
