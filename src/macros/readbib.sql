-- ---------------------------------------------------------------------------
-- .bib import, part 3 of 3: read_bib(path), a table macro reading .bib
-- files into the read_marc nested shape (record_no, file, control_number,
-- leader, fields), so every marc_* function works on the result and
-- COPY (SELECT * FROM read_bib('x.bib')) TO 'x.mrc' (FORMAT marc) writes
-- binary MARC.
--
-- Scope: a line-oriented parser for the subset of .bib syntax that
-- marc_biblatex/marc_bibtex emit and hand-written files typically use --
-- one entry per @type{key, block, one field per line, values in braces
-- (nested braces survive), in double quotes, or bare, with ' # '
-- concatenation between parts.  @comment, @preamble and @string lines are
-- skipped; multi-line field values, @string expansion and a braced group
-- followed by concatenation are not supported (a full parser for those is
-- the C++ reader still planned on the roadmap).  Field names match
-- case-insensitively and both dialects' names are accepted (date/year,
-- location/address, langid/language, ...); fields with no MARC mapping
-- (journal, month, note, ...) are dropped.  LaTeX escape groups of the
-- shapes marc_bl_texchar emits ({\'e}, {\v{c}}, {\aa}, ...) are decoded
-- back to Unicode on the way in, so a .bib written by marc_bibtex reads
-- back as the record it came from.  A value entirely wrapped in one extra
-- balanced brace pair (protection, as marc_bibtex adds to titles) is
-- unwrapped on import, making export and import exact inverses.
--
-- Mapping back to MARC (the reverse of the export banner in biblatex.sql):
--   citation key -> 001
--   entry type   -> Leader/06-07 (marc_rb_typelevel) and an 008 built by
--                   marc_rb_008 with date1 at 07-10, nature of contents at
--                   24-27 ('m' thesis, 't' report) and language at 35-37;
--                   computer-file entries get the computer-file 008 layout
--                   with 008/26 'a' (dataset) or 'b' (software)
--   author       -> 100 (first name) then 700, $a verbatim
--   editor       -> 700 with $a and $4 edt
--   title        -> 245 $a (ind1 '1', ind2 '0'); subtitle -> 245 $b
--   edition      -> 250 $a
--   location     -> 264 _1 $a; publisher -> $b; date/year -> $c
--   series       -> 490 $a; number -> 490 $v
--   isbn         -> 020 $a, one field per '; '-separated value
--   issn         -> 022 $a, same rule
--   keywords     -> 650 $a, one subfield per ', '-separated keyword
--   url          -> 856 $u (ind1 '4')
--   langid       -> 008/35-37 through marc_rb_langcode
--
-- Names are stored verbatim in $a; the inverted "Family, Given" form the
-- export emits is assumed.  @misc maps to Leader/06 'o' so it re-exports
-- as @misc; bibtex-only types map as incollection/inproceedings -> inbook,
-- proceedings -> book, phdthesis/mastersthesis -> thesis, techreport ->
-- report.
-- ---------------------------------------------------------------------------

-- One field value from the text after '=': a braced group (greedy to the
-- last '}', so nested braces survive), a quoted string, or bare text with
-- ' # ' concatenation between parts.
CREATE OR REPLACE MACRO marc_rb_bibvalue(rest) AS
    CASE
        WHEN starts_with(rest, '{') THEN regexp_extract(rest, '^\{(.*)\}', 1)
        WHEN starts_with(rest, '"') THEN regexp_extract(rest, '^"(.*)"', 1)
        ELSE array_to_string(
               list_transform(regexp_split_to_array(rest, ' # '),
                 lambda p: CASE
                   WHEN starts_with(trim(p), '{') THEN regexp_extract(trim(p), '^\{(.*)\}', 1)
                   WHEN starts_with(trim(p), '"') THEN regexp_extract(trim(p), '^"(.*)"', 1)
                   ELSE trim(regexp_extract(trim(p), '^([^,]+)', 1))
                 END), '')
    END;

-- The ISO 639-2 bibliographic code for a babel langid (the reverse of
-- marc_bl_langid, matching the MARC Code List for Languages used in
-- 008/35-37); NULL when the name is unmapped, so the language positions
-- stay blank.
CREATE OR REPLACE MACRO marc_rb_langcode(langid) AS
    CASE lower(trim(coalesce(langid, '')))
        WHEN 'english' THEN 'eng'
        WHEN 'french' THEN 'fre'
        WHEN 'german' THEN 'ger'
        WHEN 'spanish' THEN 'spa'
        WHEN 'italian' THEN 'ita'
        WHEN 'portuguese' THEN 'por'
        WHEN 'russian' THEN 'rus'
        WHEN 'ukrainian' THEN 'ukr'
        WHEN 'polish' THEN 'pol'
        WHEN 'czech' THEN 'cze'
        WHEN 'slovak' THEN 'slo'
        WHEN 'hungarian' THEN 'hun'
        WHEN 'romanian' THEN 'rum'
        WHEN 'bulgarian' THEN 'bul'
        WHEN 'croatian' THEN 'hrv'
        WHEN 'serbian' THEN 'srp'
        WHEN 'slovenian' THEN 'slv'
        WHEN 'latin' THEN 'lat'
        WHEN 'greek' THEN 'gre'
        WHEN 'polutonikogreek' THEN 'grc'
        WHEN 'hebrew' THEN 'heb'
        WHEN 'arabic' THEN 'ara'
        WHEN 'farsi' THEN 'per'
        WHEN 'hindi' THEN 'hin'
        WHEN 'bengali' THEN 'ben'
        WHEN 'tamil' THEN 'tam'
        WHEN 'telugu' THEN 'tel'
        WHEN 'sanskrit' THEN 'san'
        WHEN 'japanese' THEN 'jpn'
        WHEN 'chinese' THEN 'chi'
        WHEN 'korean' THEN 'kor'
        WHEN 'vietnamese' THEN 'vie'
        WHEN 'thai' THEN 'tha'
        WHEN 'indonesian' THEN 'ind'
        WHEN 'malay' THEN 'may'
        WHEN 'dutch' THEN 'dut'
        WHEN 'swedish' THEN 'swe'
        WHEN 'norsk' THEN 'nor'
        WHEN 'danish' THEN 'dan'
        WHEN 'finnish' THEN 'fin'
        WHEN 'icelandic' THEN 'ice'
        WHEN 'irish' THEN 'gle'
        WHEN 'scottish' THEN 'gla'
        WHEN 'welsh' THEN 'wel'
        WHEN 'catalan' THEN 'cat'
        WHEN 'galician' THEN 'glg'
        WHEN 'basque' THEN 'baq'
        WHEN 'estonian' THEN 'est'
        WHEN 'latvian' THEN 'lav'
        WHEN 'lithuanian' THEN 'lit'
        WHEN 'turkish' THEN 'tur'
        WHEN 'esperanto' THEN 'epo'
        WHEN 'albanian' THEN 'alb'
        WHEN 'armenian' THEN 'arm'
        WHEN 'georgian' THEN 'geo'
        WHEN 'azerbaijani' THEN 'aze'
        WHEN 'kazakh' THEN 'kaz'
        WHEN 'uzbek' THEN 'uzb'
        WHEN 'mongolian' THEN 'mon'
        WHEN 'nepali' THEN 'nep'
        WHEN 'urdu' THEN 'urd'
        WHEN 'punjabi' THEN 'pan'
        WHEN 'gujarati' THEN 'guj'
        WHEN 'kannada' THEN 'kan'
        WHEN 'malayalam' THEN 'mal'
        WHEN 'marathi' THEN 'mar'
        WHEN 'sinhala' THEN 'sin'
        WHEN 'amharic' THEN 'amh'
        WHEN 'swahili' THEN 'swa'
        WHEN 'afrikaans' THEN 'afr'
        WHEN 'haitian' THEN 'hat'
        ELSE NULL
    END;

-- Leader/06-07 for an entry type (the reverse of marc_bl_entrytype): two
-- characters, type of record then bibliographic level.
CREATE OR REPLACE MACRO marc_rb_typelevel(bibtype) AS
    CASE lower(trim(coalesce(bibtype, '')))
        WHEN 'book' THEN 'am'
        WHEN 'inbook' THEN 'aa'
        WHEN 'incollection' THEN 'aa'
        WHEN 'inproceedings' THEN 'aa'
        WHEN 'article' THEN 'ab'
        WHEN 'periodical' THEN 'as'
        WHEN 'proceedings' THEN 'am'
        WHEN 'thesis' THEN 'am'
        WHEN 'phdthesis' THEN 'am'
        WHEN 'mastersthesis' THEN 'am'
        WHEN 'report' THEN 'am'
        WHEN 'techreport' THEN 'am'
        WHEN 'online' THEN 'ai'
        WHEN 'dataset' THEN 'mm'
        WHEN 'software' THEN 'mm'
        WHEN 'music' THEN 'cm'
        WHEN 'video' THEN 'gm'
        WHEN 'audio' THEN 'im'
        ELSE 'om'
    END;

-- The 24-character leader for an entry type: status 'n', UTF-8 (09 'a'),
-- indicator and subfield counts '2'/'2', entry map '4500'.  Record length
-- and base address are recomputed by the COPY writer.
CREATE OR REPLACE MACRO marc_rb_leader(bibtype) AS
    '00000n' || marc_rb_typelevel(bibtype) || ' a22' || '00000' || '   ' || '4500';

-- The 40-character 008 for an entry: date type 's' with date1 from the
-- year (else 'n' and blanks), nature of contents at 24-27 ('m' thesis,
-- 't' report), language at 35-37.  Computer-file entries (dataset,
-- software) get the computer-file layout with 008/26 'a' (numeric data)
-- or 'b' (program).  Unmapped positions stay blank.
CREATE OR REPLACE MACRO marc_rb_008(bibtype, year, lang) AS
    CASE WHEN lower(trim(coalesce(bibtype, ''))) IN ('dataset', 'software')
         THEN '000000'
              || CASE WHEN year IS NOT NULL THEN 's' ELSE 'n' END
              || lpad(coalesce(year, ''), 4, ' ')
              || '    '
              || '   '
              || '        '
              || CASE lower(trim(bibtype)) WHEN 'dataset' THEN 'a' WHEN 'software' THEN 'b' ELSE ' ' END
              || '        '
              || lpad(coalesce(lang, ''), 3, ' ')
              || '  '
         ELSE '000000'
              || CASE WHEN year IS NOT NULL THEN 's' ELSE 'n' END
              || lpad(coalesce(year, ''), 4, ' ')
              || '    '
              || '   '
              || '    '
              || ' '
              || ' '
              || lpad(CASE lower(trim(coalesce(bibtype, '')))
                        WHEN 'thesis' THEN 'm'
                        WHEN 'phdthesis' THEN 'm'
                        WHEN 'mastersthesis' THEN 'm'
                        WHEN 'report' THEN 't'
                        WHEN 'techreport' THEN 't'
                        ELSE '' END, 4, ' ')
              || ' '
              || ' '
              || ' '
              || ' '
              || ' '
              || ' '
              || ' '
              || lpad(coalesce(lang, ''), 3, ' ')
              || ' '
              || ' '
    END;

-- A subfield list from {code, value} pairs with absent values dropped;
-- NULL when nothing is left (the shape read_marc uses for data fields).
CREATE OR REPLACE MACRO marc_rb_sflist(pairs) AS
    CASE WHEN len(list_filter(pairs, lambda s: s.value IS NOT NULL AND s.value != '')) = 0
         THEN NULL
         ELSE list_filter(pairs, lambda s: s.value IS NOT NULL AND s.value != '')
    END;

-- One brace group's decoded character: groups of the form '{\<body>}'
-- (the shapes marc_bl_texchar emits) map back through the reverse of that
-- table; anything else - ordinary braced text like {Braced}, unknown
-- commands - passes through unchanged.
CREATE OR REPLACE MACRO marc_rb_texgroup(g) AS
    CASE WHEN starts_with(g, '{' || chr(92))
         THEN CASE substr(g, 3, len(g) - 3)
            WHEN '''a' THEN 'á'
            WHEN '''e' THEN 'é'
            WHEN '''i' THEN 'í'
            WHEN '''o' THEN 'ó'
            WHEN '''u' THEN 'ú'
            WHEN '''y' THEN 'ý'
            WHEN '''c' THEN 'ć'
            WHEN '''l' THEN 'ĺ'
            WHEN '''n' THEN 'ń'
            WHEN '''r' THEN 'ŕ'
            WHEN '''s' THEN 'ś'
            WHEN '''z' THEN 'ź'
            WHEN '''A' THEN 'Á'
            WHEN '''E' THEN 'É'
            WHEN '''I' THEN 'Í'
            WHEN '''O' THEN 'Ó'
            WHEN '''U' THEN 'Ú'
            WHEN '''Y' THEN 'Ý'
            WHEN '''C' THEN 'Ć'
            WHEN '''L' THEN 'Ĺ'
            WHEN '''N' THEN 'Ń'
            WHEN '''R' THEN 'Ŕ'
            WHEN '''S' THEN 'Ś'
            WHEN '''Z' THEN 'Ź'
            WHEN '`a' THEN 'à'
            WHEN '`e' THEN 'è'
            WHEN '`i' THEN 'ì'
            WHEN '`o' THEN 'ò'
            WHEN '`u' THEN 'ù'
            WHEN '`A' THEN 'À'
            WHEN '`E' THEN 'È'
            WHEN '`I' THEN 'Ì'
            WHEN '`O' THEN 'Ò'
            WHEN '`U' THEN 'Ù'
            WHEN '^a' THEN 'â'
            WHEN '^e' THEN 'ê'
            WHEN '^i' THEN 'î'
            WHEN '^o' THEN 'ô'
            WHEN '^u' THEN 'û'
            WHEN '^A' THEN 'Â'
            WHEN '^E' THEN 'Ê'
            WHEN '^I' THEN 'Î'
            WHEN '^O' THEN 'Ô'
            WHEN '^U' THEN 'Û'
            WHEN '~a' THEN 'ã'
            WHEN '~n' THEN 'ñ'
            WHEN '~o' THEN 'õ'
            WHEN '~A' THEN 'Ã'
            WHEN '~N' THEN 'Ñ'
            WHEN '~O' THEN 'Õ'
            WHEN '"a' THEN 'ä'
            WHEN '"e' THEN 'ë'
            WHEN '"i' THEN 'ï'
            WHEN '"o' THEN 'ö'
            WHEN '"u' THEN 'ü'
            WHEN '"y' THEN 'ÿ'
            WHEN '"A' THEN 'Ä'
            WHEN '"E' THEN 'Ë'
            WHEN '"I' THEN 'Ï'
            WHEN '"O' THEN 'Ö'
            WHEN '"U' THEN 'Ü'
            WHEN '"Y' THEN 'Ÿ'
            WHEN 'aa' THEN 'å'
            WHEN 'AA' THEN 'Å'
            WHEN 'r{u}' THEN 'ů'
            WHEN 'r{U}' THEN 'Ů'
            WHEN 'c{c}' THEN 'ç'
            WHEN 'c{C}' THEN 'Ç'
            WHEN 'c{s}' THEN 'ş'
            WHEN 'c{S}' THEN 'Ş'
            WHEN 'c{t}' THEN 'ţ'
            WHEN 'c{T}' THEN 'Ţ'
            WHEN 'v{c}' THEN 'č'
            WHEN 'v{d}' THEN 'ď'
            WHEN 'v{e}' THEN 'ě'
            WHEN 'v{n}' THEN 'ň'
            WHEN 'v{r}' THEN 'ř'
            WHEN 'v{s}' THEN 'š'
            WHEN 'v{t}' THEN 'ť'
            WHEN 'v{z}' THEN 'ž'
            WHEN 'v{C}' THEN 'Č'
            WHEN 'v{D}' THEN 'Ď'
            WHEN 'v{E}' THEN 'Ě'
            WHEN 'v{N}' THEN 'Ň'
            WHEN 'v{R}' THEN 'Ř'
            WHEN 'v{S}' THEN 'Š'
            WHEN 'v{T}' THEN 'Ť'
            WHEN 'v{Z}' THEN 'Ž'
            WHEN 'k{a}' THEN 'ą'
            WHEN 'k{e}' THEN 'ę'
            WHEN 'k{A}' THEN 'Ą'
            WHEN 'k{E}' THEN 'Ę'
            WHEN '=a' THEN 'ā'
            WHEN '=e' THEN 'ē'
            WHEN '=i' THEN 'ī'
            WHEN '=o' THEN 'ō'
            WHEN '=u' THEN 'ū'
            WHEN '=A' THEN 'Ā'
            WHEN '=E' THEN 'Ē'
            WHEN '=I' THEN 'Ī'
            WHEN '=O' THEN 'Ō'
            WHEN '=U' THEN 'Ū'
            WHEN 'u{a}' THEN 'ă'
            WHEN 'u{A}' THEN 'Ă'
            WHEN 'H{o}' THEN 'ő'
            WHEN 'H{u}' THEN 'ű'
            WHEN 'H{O}' THEN 'Ő'
            WHEN 'H{U}' THEN 'Ű'
            WHEN 'o' THEN 'ø'
            WHEN 'O' THEN 'Ø'
            WHEN 'l' THEN 'ł'
            WHEN 'L' THEN 'Ł'
            WHEN 'ae' THEN 'æ'
            WHEN 'AE' THEN 'Æ'
            WHEN 'oe' THEN 'œ'
            WHEN 'OE' THEN 'Œ'
            WHEN 'ss' THEN 'ß'
            WHEN '.z' THEN 'ż'
            WHEN '.Z' THEN 'Ż'
            ELSE g
        END
         ELSE g
    END;

-- A whole field value with every LaTeX escape group decoded back to its
-- Unicode character (the reverse of marc_bl_texescape), so a .bib written
-- by marc_bibtex reads back as the record it came from.  Brace groups
-- that are not escapes are left alone.
CREATE OR REPLACE MACRO marc_rb_texdecode(v) AS
    CASE WHEN v IS NULL THEN NULL
         ELSE list_reduce(
                regexp_extract_all(v::VARCHAR, '\{[^{}]*\{[^{}]*\}[^{}]*\}|\{[^{}]*\}'),
                lambda acc, g: replace(acc, g, marc_rb_texgroup(g)),
                v::VARCHAR)
    END;

-- One layer of protection braces removed when a value is entirely wrapped
-- in a balanced outer pair - the shape marc_bibtex gives titles so styles
-- cannot lowercase them.  Values that merely start or end with a brace,
-- or whose outer pair closes early, pass through unchanged.
CREATE OR REPLACE MACRO marc_rb_unprotect(v) AS
    CASE WHEN v IS NULL OR NOT starts_with(v, '{') OR NOT ends_with(v, '}') OR len(v) < 2
         THEN v
         ELSE CASE WHEN list_reduce(regexp_split_to_array(substr(v, 2, len(v) - 2), ''),
                            lambda acc, c: CASE
                                WHEN acc < 0 THEN acc
                                WHEN acc + CASE c WHEN '{' THEN 1 WHEN '}' THEN -1 ELSE 0 END = 0 THEN -1
                                ELSE acc + CASE c WHEN '{' THEN 1 WHEN '}' THEN -1 ELSE 0 END
                            END,
                            1) = 1
                   THEN substr(v, 2, len(v) - 2)
                   ELSE v
              END
    END;

