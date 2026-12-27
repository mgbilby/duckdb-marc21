-- ---------------------------------------------------------------------------
-- .bib export and import, part 1 of 3: the shared marc_bl_* helpers and the
-- BibLaTeX export macro.  Classic BibTeX export lives in bibtex.sql and the
-- read_bib import reader in readbib.sql; both build on the helpers here.
--
-- marc_biblatex(leader, fields) returns one BibLaTeX entry per record as
-- text.  The mapping is written from the public specifications - MARC 21
-- (Library of Congress), the BibLaTeX manual and the babel language
-- definitions - as an original implementation:
--
--   entry type  Leader/06-07, plus 008/24-27 nature of contents ('m'
--               theses, 't' technical reports) for language material and,
--               for computer files (Leader/06 'm'), 008/26 type of file:
--                 a + m -> book        a + s -> periodical
--                 a + b -> article     a + a -> inbook
--                 a + i -> online      thesis -> thesis
--                 report -> report     c/d -> music
--                 e/f -> book          g -> video
--                 i/j -> audio         m + 008/26 'a' -> dataset
--                 m + 008/26 'b' -> software   other m -> online
--                 anything else -> misc
--   citation key the 001 with every character outside [A-Za-z0-9_.:/+-]
--               replaced by '_' (.bib keys cannot hold spaces or commas);
--               'record' when the record has no 001
--   author      100/700 $a whose relator ($4 code, else $e term) is not
--               'edt'/'editor', joined with ' and '
--   editor      the same fields whose relator is 'edt' or 'editor'
--   title       245 $a with ISBD punctuation trimmed; subtitle 245 $b
--   edition     250 $a
--   location    264 _1 $a, else 260 $a, else any 264 $a
--   publisher   the same provision field's $b
--   date        the first four-digit year in that field's $c, else 008/07-10
--   series      490 $a;  number 490 $v
--   isbn        020 $a through marc_isbn13 (the raw value when it does not
--               normalize), multiple values joined with '; '
--   issn        022 $a through marc_issn, same rule
--   url         the first 856 $u, untrimmed
--   langid      008/35-37 through the ISO 639-2 to babel table in
--               marc_bl_langid
--   keywords    every 650 $a, joined with ', '
--
-- Fields with no source data are absent, not empty.  Values go out raw
-- inside braces with CR/LF stripped, so one entry is one text value.
-- Names are emitted in their MARC $a (inverted) form, which BibLaTeX
-- reads as "Family, Given"; 1XX/7XX $b/$c/$d/$q are not mapped yet, and
-- only the first 856 $u is emitted.
--
--     COPY (SELECT marc_biblatex(leader, fields) AS entry
--           FROM read_marc('bibs.mrc'))
--     TO 'bibs.bib' (FORMAT csv, HEADER false, QUOTE '', ESCAPE '');
-- ---------------------------------------------------------------------------

-- Trailing ISBD separators ( / : ; , ) and any CR/LF stripped; NULL when
-- nothing is left.
CREATE OR REPLACE MACRO marc_bl_chomp(v) AS
    nullif(trim(regexp_replace(replace(replace(coalesce(v::VARCHAR, ''), chr(13), ' '), chr(10), ' '),
               '[\s/:;,]+$', '')), '');

-- As marc_bl_chomp but a trailing period goes too (dates, name dates).
CREATE OR REPLACE MACRO marc_bl_chompd(v) AS
    nullif(trim(regexp_replace(replace(replace(coalesce(v::VARCHAR, ''), chr(13), ' '), chr(10), ' '),
               '[\s/:;,.]+$', '')), '');

-- One '  name = {value},' entry line, or NULL when the value is absent or
-- empty.  Values are emitted raw inside the braces.
CREATE OR REPLACE MACRO marc_bl_field(name, value) AS
    CASE WHEN nullif(trim(coalesce(value::VARCHAR, '')), '') IS NOT NULL
         THEN '  ' || name || ' = {' || trim(value::VARCHAR) || '},'
    END;

-- The first subfield value of one field struct f; NULL-safe, so a missing
-- provision field or control field yields NULL rather than an error.
CREATE OR REPLACE MACRO marc_bl_sf(f, code_) AS
    CASE WHEN f IS NOT NULL AND f.subfields IS NOT NULL
         THEN list_transform(list_filter(f.subfields, lambda s: s.code = code_),
                             lambda s: s.value)[1]
    END;

-- The chomped, non-empty values of code_ across every field with tag_.
CREATE OR REPLACE MACRO marc_bl_values(fields, tag_, code_) AS
    list_filter(list_transform(marc_subfields(fields, tag_, code_),
                               lambda v: marc_bl_chomp(v)),
                lambda v: v IS NOT NULL);

-- One 100/700 field as a BibLaTeX name: the $a form, which reads as
-- "Family, Given".  NULL when the field has no $a.
CREATE OR REPLACE MACRO marc_bl_name(f) AS
    marc_bl_chomp(marc_bl_sf(f, 'a'));

-- The role of one 100/700 field: 'editor' when its relator ($4 code, else
-- $e term) says editor, 'author' otherwise.
CREATE OR REPLACE MACRO marc_bl_role(f) AS
    CASE WHEN lower(trim(coalesce(marc_bl_sf(f, '4'), ''))) = 'edt'
           OR lower(coalesce(marc_bl_sf(f, 'e'), '')) LIKE '%editor%'
         THEN 'editor' ELSE 'author' END;

-- The names of every 100/700 field with the given role, in field order.
CREATE OR REPLACE MACRO marc_bl_names(fields, role) AS
    list_transform(
        list_filter(fields, lambda f: f.tag IN ('100', '700')
                    AND marc_bl_role(f) = role
                    AND marc_bl_name(f) IS NOT NULL),
        lambda f: marc_bl_name(f));

-- The provision field: RDA 264 _1 preferred, then 260, then any 264.
CREATE OR REPLACE MACRO marc_bl_pubfield(fields) AS
    coalesce(list_filter(fields, lambda f: f.tag = '264' AND f.ind2 = '1')[1],
             list_filter(fields, lambda f: f.tag = '260')[1],
             list_filter(fields, lambda f: f.tag = '264')[1]);

-- The publication date: the first four-digit year in the provision
-- field's $c, else 008/07-10 when it is four digits, else the $c value
-- unbracketed and period-trimmed.
CREATE OR REPLACE MACRO marc_bl_date(fields) AS
    coalesce(nullif(regexp_extract(coalesce(marc_bl_sf(marc_bl_pubfield(fields), 'c'), ''), '[0-9]{4}'), ''),
             nullif(regexp_extract(coalesce(marc_control_pos(marc_control_field(fields, '008'), 7, 4), ''), '^[0-9]{4}$'), ''),
             marc_bl_chompd(replace(replace(coalesce(marc_bl_sf(marc_bl_pubfield(fields), 'c'), ''), '[', ''), ']', '')));

-- The citation key: the 001 with characters outside [A-Za-z0-9_.:/+-]
-- replaced by '_', else 'record'.
CREATE OR REPLACE MACRO marc_bl_key(fields) AS
    coalesce(nullif(regexp_replace(trim(coalesce(marc_control_field(fields, '001'), '')),
                                   '[^A-Za-z0-9_.:/+-]', '_', 'g'), ''), 'record');

-- 008/35-37 as a babel langid: ISO 639-2 registry codes (bibliographic and
-- terminological aliases both listed) mapped to the language names babel
-- defines.  NULL when the code is absent or unmapped, so langid is omitted
-- rather than emitted invalid.
CREATE OR REPLACE MACRO marc_bl_langid(fields) AS
    CASE lower(coalesce(marc_control_pos(marc_control_field(fields, '008'), 35, 3), ''))
        WHEN 'eng' THEN 'english'
        WHEN 'fra' THEN 'french'
        WHEN 'fre' THEN 'french'
        WHEN 'deu' THEN 'german'
        WHEN 'ger' THEN 'german'
        WHEN 'spa' THEN 'spanish'
        WHEN 'ita' THEN 'italian'
        WHEN 'por' THEN 'portuguese'
        WHEN 'rus' THEN 'russian'
        WHEN 'ukr' THEN 'ukrainian'
        WHEN 'pol' THEN 'polish'
        WHEN 'ces' THEN 'czech'
        WHEN 'cze' THEN 'czech'
        WHEN 'slk' THEN 'slovak'
        WHEN 'slo' THEN 'slovak'
        WHEN 'hun' THEN 'hungarian'
        WHEN 'ron' THEN 'romanian'
        WHEN 'rum' THEN 'romanian'
        WHEN 'bul' THEN 'bulgarian'
        WHEN 'hrv' THEN 'croatian'
        WHEN 'srp' THEN 'serbian'
        WHEN 'slv' THEN 'slovenian'
        WHEN 'lat' THEN 'latin'
        WHEN 'ell' THEN 'greek'
        WHEN 'gre' THEN 'greek'
        WHEN 'grc' THEN 'polutonikogreek'
        WHEN 'heb' THEN 'hebrew'
        WHEN 'ara' THEN 'arabic'
        WHEN 'fas' THEN 'farsi'
        WHEN 'per' THEN 'farsi'
        WHEN 'hin' THEN 'hindi'
        WHEN 'ben' THEN 'bengali'
        WHEN 'tam' THEN 'tamil'
        WHEN 'tel' THEN 'telugu'
        WHEN 'san' THEN 'sanskrit'
        WHEN 'jpn' THEN 'japanese'
        WHEN 'zho' THEN 'chinese'
        WHEN 'chi' THEN 'chinese'
        WHEN 'kor' THEN 'korean'
        WHEN 'vie' THEN 'vietnamese'
        WHEN 'tha' THEN 'thai'
        WHEN 'ind' THEN 'indonesian'
        WHEN 'msa' THEN 'malay'
        WHEN 'may' THEN 'malay'
        WHEN 'nld' THEN 'dutch'
        WHEN 'dut' THEN 'dutch'
        WHEN 'swe' THEN 'swedish'
        WHEN 'nor' THEN 'norsk'
        WHEN 'dan' THEN 'danish'
        WHEN 'fin' THEN 'finnish'
        WHEN 'isl' THEN 'icelandic'
        WHEN 'ice' THEN 'icelandic'
        WHEN 'gle' THEN 'irish'
        WHEN 'gla' THEN 'scottish'
        WHEN 'cym' THEN 'welsh'
        WHEN 'wel' THEN 'welsh'
        WHEN 'cat' THEN 'catalan'
        WHEN 'glg' THEN 'galician'
        WHEN 'eus' THEN 'basque'
        WHEN 'baq' THEN 'basque'
        WHEN 'est' THEN 'estonian'
        WHEN 'lav' THEN 'latvian'
        WHEN 'lit' THEN 'lithuanian'
        WHEN 'tur' THEN 'turkish'
        WHEN 'epo' THEN 'esperanto'
        WHEN 'sqi' THEN 'albanian'
        WHEN 'alb' THEN 'albanian'
        WHEN 'hye' THEN 'armenian'
        WHEN 'arm' THEN 'armenian'
        WHEN 'kat' THEN 'georgian'
        WHEN 'geo' THEN 'georgian'
        WHEN 'aze' THEN 'azerbaijani'
        WHEN 'kaz' THEN 'kazakh'
        WHEN 'uzb' THEN 'uzbek'
        WHEN 'mon' THEN 'mongolian'
        WHEN 'nep' THEN 'nepali'
        WHEN 'urd' THEN 'urdu'
        WHEN 'pan' THEN 'punjabi'
        WHEN 'guj' THEN 'gujarati'
        WHEN 'kan' THEN 'kannada'
        WHEN 'mal' THEN 'malayalam'
        WHEN 'mar' THEN 'marathi'
        WHEN 'sin' THEN 'sinhala'
        WHEN 'amh' THEN 'amharic'
        WHEN 'swa' THEN 'swahili'
        WHEN 'afr' THEN 'afrikaans'
        WHEN 'hat' THEN 'haitian'
        ELSE NULL
    END;

-- The BibLaTeX entry type for a record (the banner table above).
CREATE OR REPLACE MACRO marc_bl_entrytype(leader, fields) AS
    CASE
        WHEN marc_record_type(leader) = 'a' THEN
            CASE
                WHEN contains(coalesce(marc_control_pos(marc_control_field(fields, '008'), 24, 4), ''), 'm') THEN 'thesis'
                WHEN contains(coalesce(marc_control_pos(marc_control_field(fields, '008'), 24, 4), ''), 't') THEN 'report'
                WHEN marc_bib_level(leader) = 's' THEN 'periodical'
                WHEN marc_bib_level(leader) = 'b' THEN 'article'
                WHEN marc_bib_level(leader) = 'a' THEN 'inbook'
                WHEN marc_bib_level(leader) = 'i' THEN 'online'
                ELSE 'book'
            END
        WHEN marc_record_type(leader) = 't' THEN 'book'
        WHEN marc_record_type(leader) IN ('c', 'd') THEN 'music'
        WHEN marc_record_type(leader) IN ('e', 'f') THEN 'book'
        WHEN marc_record_type(leader) = 'g' THEN 'video'
        WHEN marc_record_type(leader) IN ('i', 'j') THEN 'audio'
        WHEN marc_record_type(leader) = 'm' THEN
            CASE marc_control_pos(marc_control_field(fields, '008'), 26, 1)
                WHEN 'a' THEN 'dataset'
                WHEN 'b' THEN 'software'
                ELSE 'online'
            END
        ELSE 'misc'
    END;

