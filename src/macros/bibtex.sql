-- ---------------------------------------------------------------------------
-- .bib export, part 2 of 3: classic BibTeX (marc_bibtex).  It shares the
-- marc_bl_* helpers from biblatex.sql and differs in three ways, following
-- the roadmapped degradation for ASCII-era toolchains:
--
--   entry types the BibLaTeX type mapped down to what classic styles
--               know: book, article, inbook, phdthesis/mastersthesis
--               (split on 502 $a mentioning 'master'), techreport, and
--               misc for everything else (periodicals included)
--   field names  address for location, year for date, language for
--               langid; title carries 'Title: Subtitle' as one value
--   ASCII         characters with a LaTeX form are escaped (é becomes
--               {\'e}), titles are wrapped in an extra pair of braces so
--               styles do not lowercase proper nouns, and characters with
--               no LaTeX form stay UTF-8 rather than being dropped, which
--               needs a Unicode-aware toolchain such as bibtexu
--
--     COPY (SELECT marc_bibtex(leader, fields) AS entry
--           FROM read_marc('bibs.mrc'))
--     TO 'bibs.bib' (FORMAT csv, HEADER false, QUOTE '', ESCAPE '');
-- ---------------------------------------------------------------------------

-- One braced LaTeX command: '{' + '\' + cmd + arg + '}', so {'a} with
-- cmd chr(39) is {\'a} and cmd 'v' with arg '{c}' is {\v{c}}.
CREATE OR REPLACE MACRO marc_bl_texcmd(cmd, arg) AS
    '{' || chr(92) || cmd || arg || '}';

-- One character's LaTeX form, or the character itself when the table has
-- no entry for it.  Written from the accent and special-character commands
-- documented in the LaTeX literature (Lamport, "LaTeX: A Document
-- Preparation System", and the comprehensive LaTeX symbol list); extend by
-- adding WHEN lines.
CREATE OR REPLACE MACRO marc_bl_texchar(c) AS
    CASE c
        WHEN 'á' THEN marc_bl_texcmd(chr(39), 'a')
        WHEN 'é' THEN marc_bl_texcmd(chr(39), 'e')
        WHEN 'í' THEN marc_bl_texcmd(chr(39), 'i')
        WHEN 'ó' THEN marc_bl_texcmd(chr(39), 'o')
        WHEN 'ú' THEN marc_bl_texcmd(chr(39), 'u')
        WHEN 'ý' THEN marc_bl_texcmd(chr(39), 'y')
        WHEN 'ć' THEN marc_bl_texcmd(chr(39), 'c')
        WHEN 'ĺ' THEN marc_bl_texcmd(chr(39), 'l')
        WHEN 'ń' THEN marc_bl_texcmd(chr(39), 'n')
        WHEN 'ŕ' THEN marc_bl_texcmd(chr(39), 'r')
        WHEN 'ś' THEN marc_bl_texcmd(chr(39), 's')
        WHEN 'ź' THEN marc_bl_texcmd(chr(39), 'z')
        WHEN 'Á' THEN marc_bl_texcmd(chr(39), 'A')
        WHEN 'É' THEN marc_bl_texcmd(chr(39), 'E')
        WHEN 'Í' THEN marc_bl_texcmd(chr(39), 'I')
        WHEN 'Ó' THEN marc_bl_texcmd(chr(39), 'O')
        WHEN 'Ú' THEN marc_bl_texcmd(chr(39), 'U')
        WHEN 'Ý' THEN marc_bl_texcmd(chr(39), 'Y')
        WHEN 'Ć' THEN marc_bl_texcmd(chr(39), 'C')
        WHEN 'Ĺ' THEN marc_bl_texcmd(chr(39), 'L')
        WHEN 'Ń' THEN marc_bl_texcmd(chr(39), 'N')
        WHEN 'Ŕ' THEN marc_bl_texcmd(chr(39), 'R')
        WHEN 'Ś' THEN marc_bl_texcmd(chr(39), 'S')
        WHEN 'Ź' THEN marc_bl_texcmd(chr(39), 'Z')
        WHEN 'à' THEN marc_bl_texcmd(chr(96), 'a')
        WHEN 'è' THEN marc_bl_texcmd(chr(96), 'e')
        WHEN 'ì' THEN marc_bl_texcmd(chr(96), 'i')
        WHEN 'ò' THEN marc_bl_texcmd(chr(96), 'o')
        WHEN 'ù' THEN marc_bl_texcmd(chr(96), 'u')
        WHEN 'À' THEN marc_bl_texcmd(chr(96), 'A')
        WHEN 'È' THEN marc_bl_texcmd(chr(96), 'E')
        WHEN 'Ì' THEN marc_bl_texcmd(chr(96), 'I')
        WHEN 'Ò' THEN marc_bl_texcmd(chr(96), 'O')
        WHEN 'Ù' THEN marc_bl_texcmd(chr(96), 'U')
        WHEN 'â' THEN marc_bl_texcmd(chr(94), 'a')
        WHEN 'ê' THEN marc_bl_texcmd(chr(94), 'e')
        WHEN 'î' THEN marc_bl_texcmd(chr(94), 'i')
        WHEN 'ô' THEN marc_bl_texcmd(chr(94), 'o')
        WHEN 'û' THEN marc_bl_texcmd(chr(94), 'u')
        WHEN 'Â' THEN marc_bl_texcmd(chr(94), 'A')
        WHEN 'Ê' THEN marc_bl_texcmd(chr(94), 'E')
        WHEN 'Î' THEN marc_bl_texcmd(chr(94), 'I')
        WHEN 'Ô' THEN marc_bl_texcmd(chr(94), 'O')
        WHEN 'Û' THEN marc_bl_texcmd(chr(94), 'U')
        WHEN 'ã' THEN marc_bl_texcmd(chr(126), 'a')
        WHEN 'ñ' THEN marc_bl_texcmd(chr(126), 'n')
        WHEN 'õ' THEN marc_bl_texcmd(chr(126), 'o')
        WHEN 'Ã' THEN marc_bl_texcmd(chr(126), 'A')
        WHEN 'Ñ' THEN marc_bl_texcmd(chr(126), 'N')
        WHEN 'Õ' THEN marc_bl_texcmd(chr(126), 'O')
        WHEN 'ä' THEN marc_bl_texcmd(chr(34), 'a')
        WHEN 'ë' THEN marc_bl_texcmd(chr(34), 'e')
        WHEN 'ï' THEN marc_bl_texcmd(chr(34), 'i')
        WHEN 'ö' THEN marc_bl_texcmd(chr(34), 'o')
        WHEN 'ü' THEN marc_bl_texcmd(chr(34), 'u')
        WHEN 'ÿ' THEN marc_bl_texcmd(chr(34), 'y')
        WHEN 'Ä' THEN marc_bl_texcmd(chr(34), 'A')
        WHEN 'Ë' THEN marc_bl_texcmd(chr(34), 'E')
        WHEN 'Ï' THEN marc_bl_texcmd(chr(34), 'I')
        WHEN 'Ö' THEN marc_bl_texcmd(chr(34), 'O')
        WHEN 'Ü' THEN marc_bl_texcmd(chr(34), 'U')
        WHEN 'Ÿ' THEN marc_bl_texcmd(chr(34), 'Y')
        WHEN 'å' THEN marc_bl_texcmd('a', 'a')
        WHEN 'Å' THEN marc_bl_texcmd('A', 'A')
        WHEN 'ů' THEN marc_bl_texcmd('r', '{u}')
        WHEN 'Ů' THEN marc_bl_texcmd('r', '{U}')
        WHEN 'ç' THEN marc_bl_texcmd('c', '{c}')
        WHEN 'Ç' THEN marc_bl_texcmd('c', '{C}')
        WHEN 'ş' THEN marc_bl_texcmd('c', '{s}')
        WHEN 'Ş' THEN marc_bl_texcmd('c', '{S}')
        WHEN 'ţ' THEN marc_bl_texcmd('c', '{t}')
        WHEN 'Ţ' THEN marc_bl_texcmd('c', '{T}')
        WHEN 'č' THEN marc_bl_texcmd('v', '{c}')
        WHEN 'ď' THEN marc_bl_texcmd('v', '{d}')
        WHEN 'ě' THEN marc_bl_texcmd('v', '{e}')
        WHEN 'ň' THEN marc_bl_texcmd('v', '{n}')
        WHEN 'ř' THEN marc_bl_texcmd('v', '{r}')
        WHEN 'š' THEN marc_bl_texcmd('v', '{s}')
        WHEN 'ť' THEN marc_bl_texcmd('v', '{t}')
        WHEN 'ž' THEN marc_bl_texcmd('v', '{z}')
        WHEN 'Č' THEN marc_bl_texcmd('v', '{C}')
        WHEN 'Ď' THEN marc_bl_texcmd('v', '{D}')
        WHEN 'Ě' THEN marc_bl_texcmd('v', '{E}')
        WHEN 'Ň' THEN marc_bl_texcmd('v', '{N}')
        WHEN 'Ř' THEN marc_bl_texcmd('v', '{R}')
        WHEN 'Š' THEN marc_bl_texcmd('v', '{S}')
        WHEN 'Ť' THEN marc_bl_texcmd('v', '{T}')
        WHEN 'Ž' THEN marc_bl_texcmd('v', '{Z}')
        WHEN 'ą' THEN marc_bl_texcmd('k', '{a}')
        WHEN 'ę' THEN marc_bl_texcmd('k', '{e}')
        WHEN 'Ą' THEN marc_bl_texcmd('k', '{A}')
        WHEN 'Ę' THEN marc_bl_texcmd('k', '{E}')
        WHEN 'ā' THEN marc_bl_texcmd('=', 'a')
        WHEN 'ē' THEN marc_bl_texcmd('=', 'e')
        WHEN 'ī' THEN marc_bl_texcmd('=', 'i')
        WHEN 'ō' THEN marc_bl_texcmd('=', 'o')
        WHEN 'ū' THEN marc_bl_texcmd('=', 'u')
        WHEN 'Ā' THEN marc_bl_texcmd('=', 'A')
        WHEN 'Ē' THEN marc_bl_texcmd('=', 'E')
        WHEN 'Ī' THEN marc_bl_texcmd('=', 'I')
        WHEN 'Ō' THEN marc_bl_texcmd('=', 'O')
        WHEN 'Ū' THEN marc_bl_texcmd('=', 'U')
        WHEN 'ă' THEN marc_bl_texcmd('u', '{a}')
        WHEN 'Ă' THEN marc_bl_texcmd('u', '{A}')
        WHEN 'ő' THEN marc_bl_texcmd('H', '{o}')
        WHEN 'ű' THEN marc_bl_texcmd('H', '{u}')
        WHEN 'Ő' THEN marc_bl_texcmd('H', '{O}')
        WHEN 'Ű' THEN marc_bl_texcmd('H', '{U}')
        WHEN 'ø' THEN marc_bl_texcmd('o', '')
        WHEN 'Ø' THEN marc_bl_texcmd('O', '')
        WHEN 'ł' THEN marc_bl_texcmd('l', '')
        WHEN 'Ł' THEN marc_bl_texcmd('L', '')
        WHEN 'æ' THEN marc_bl_texcmd('ae', '')
        WHEN 'Æ' THEN marc_bl_texcmd('AE', '')
        WHEN 'œ' THEN marc_bl_texcmd('oe', '')
        WHEN 'Œ' THEN marc_bl_texcmd('OE', '')
        WHEN 'ß' THEN marc_bl_texcmd('ss', '')
        WHEN 'ż' THEN marc_bl_texcmd('.', 'z')
        WHEN 'Ż' THEN marc_bl_texcmd('.', 'Z')
        ELSE c
    END;

-- A whole value with every mapped character replaced by its LaTeX form.
CREATE OR REPLACE MACRO marc_bl_texescape(v) AS
    CASE WHEN v IS NULL THEN NULL
         ELSE array_to_string(list_transform(regexp_split_to_array(v::VARCHAR, ''),
                                              lambda c: marc_bl_texchar(c)), '')
    END;

-- The classic BibTeX entry type: the BibLaTeX type mapped down to what
-- classic styles know; theses split on 502 $a ('master' -> mastersthesis,
-- else phdthesis).
CREATE OR REPLACE MACRO marc_btx_entrytype(leader, fields) AS
    CASE marc_bl_entrytype(leader, fields)
        WHEN 'book' THEN 'book'
        WHEN 'article' THEN 'article'
        WHEN 'inbook' THEN 'inbook'
        WHEN 'thesis' THEN CASE WHEN lower(coalesce(marc_subfield(fields, '502', 'a'), '')) LIKE '%master%'
                                THEN 'mastersthesis' ELSE 'phdthesis' END
        WHEN 'report' THEN 'techreport'
        ELSE 'misc'
    END;

-- The 245 as one brace-protected classic title: 'Title: Subtitle' inside
-- an extra pair of braces so styles cannot lowercase proper nouns; NULL
-- when the record has neither $a nor $b.
CREATE OR REPLACE MACRO marc_btx_title(fields) AS
    CASE WHEN marc_bl_chomp(marc_subfield(fields, '245', 'a')) IS NOT NULL
           OR marc_bl_chomp(marc_subfield(fields, '245', 'b')) IS NOT NULL
         THEN '{' || concat_ws(': ', marc_bl_chomp(marc_subfield(fields, '245', 'a')),
                                     marc_bl_chomp(marc_subfield(fields, '245', 'b'))) || '}'
    END;

-- One field line with the value LaTeX-escaped (classic BibTeX wants ASCII).
CREATE OR REPLACE MACRO marc_btx_field(name, value) AS
    marc_bl_field(name, marc_bl_texescape(value));

