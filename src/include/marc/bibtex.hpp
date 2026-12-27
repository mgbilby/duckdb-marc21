//! BibTeX/BibLaTeX mapping layer: MARC record <-> .bib text, both directions.
//!
//! Deliberately DuckDB-free like core.hpp so the mapping compiles and
//! unit-tests standalone.  WriteBib is byte-exact with the SQL macros
//! marc_biblatex (src/macros/biblatex.sql) and marc_bibtex
//! (src/macros/bibtex.sql); ParseBib inverts them following read_bib
//! (src/macros/readbib.sql).
//!
//! Mapping summary (from the SQL banner comments):
//!   entry type  Leader/06-07, plus 008/24-27 nature of contents ('m'
//!               theses, 't' technical reports) for language material and,
//!               for computer files (Leader/06 'm'), 008/26 type of file
//!   citation key the 001 with every character outside [A-Za-z0-9_.:/+-]
//!               replaced by '_' ('record' when the record has no 001)
//!   author      100/700 $a whose relator ($4 code, else $e term) is not
//!               'edt'/'editor', joined with ' and '
//!   editor      the same fields whose relator is 'edt' or 'editor'
//!   title       245 $a with ISBD punctuation trimmed; subtitle 245 $b
//!   edition     250 $a
//!   location    264 _1 $a, else 260 $a, else any 264 $a
//!   publisher   the same provision field's $b
//!   date        the first four-digit year in that field's $c, else 008/07-10
//!   series      490 $a;  number 490 $v
//!   isbn        020 $a through NormalizeIsbn (raw value when it does not
//!               normalize), multiple values joined with '; '
//!   issn        022 $a through NormalizeIssn, same rule
//!   url         the first 856 $u
//!   langid      008/35-37 through the ISO 639-2 to babel table
//!   keywords    every 650 $a, joined with ', '
//!
//! The BIBTEX dialect degrades entry types (thesis -> phdthesis/mastersthesis
//! split on 502 $a, report -> techreport, everything else not book/article/
//! inbook -> misc), renames fields (location -> address, date -> year,
//! langid -> language), combines title+subtitle as 'Title: Subtitle' inside
//! an extra pair of protection braces, and escapes mapped Unicode characters
//! to their LaTeX forms (e-acute becomes {\'e}); characters with no LaTeX
//! form stay UTF-8.
//!
//! ParseBib is a line-oriented parser for the subset of .bib syntax the
//! writers emit and hand-written files typically use: one entry per
//! @type{key, block, one field per line, values in braces (nested braces
//! survive), in double quotes, or bare, with ' # ' concatenation between
//! parts.  @comment, @preamble and @string lines are skipped.  Field names
//! match case-insensitively and both dialects' names are accepted
//! (date/year, location/address, langid/language); fields with no MARC
//! mapping are dropped.  LaTeX escape groups of the shapes the writer emits
//! are decoded back to Unicode, and a value entirely wrapped in one extra
//! balanced brace pair (title protection) is unwrapped, so export and import
//! are exact inverses.
#pragma once

#include "marc/core.hpp"

namespace marc {

// ---- bibtex.cpp -----------------------------------------------------------

// The two .bib dialects.  BIBLATEX emits the full BibLaTeX field set;
// BIBTEX degrades to classic BibTeX (see the header comment above).
enum class BibDialect { BIBLATEX, BIBTEX };

// One record as a .bib entry, byte-exact with marc_biblatex / marc_bibtex.
std::string WriteBib(const Record &record, BibDialect dialect);

// A .bib file's text as records, following readbib.sql's read_bib mapping.
// Entries whose type is @comment/@preamble/@string are skipped; fields with
// no MARC mapping (journal, month, note, ...) are dropped.
std::vector<Record> ParseBib(std::string_view text);

} // namespace marc
