-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_format(leader) AS
    CASE
        WHEN marc_record_type(leader) = 'z'                      THEN 'authority'
        WHEN marc_record_type(leader) IN ('u', 'v', 'x', 'y')    THEN 'holdings'
        WHEN marc_record_type(leader) = 'w'                      THEN 'classification'
        WHEN marc_record_type(leader) = 'q'                      THEN 'community'
        ELSE 'bibliographic'
    END;

-- Redefinition of marc_validate (appended so marc_format exists at bind
-- time): identical to the version above except the "no 245" check applies
-- only to bibliographic records — authority/holdings/classification/
-- community formats have no title field to demand.
CREATE OR REPLACE MACRO marc_validate(leader, fields) AS
    list_filter([
        CASE WHEN length(leader) != 24
             THEN 'leader is ' || length(leader) || ' chars, expected 24' END,
        CASE WHEN substr(leader, 10, 1) NOT IN ('a', ' ')
             THEN 'leader/09 is ' || substr(leader, 10, 1) || ', expected ''a'' or blank' END,
        CASE WHEN len(list_filter(fields, lambda f: length(f.tag) != 3)) > 0
             THEN 'tag not 3 characters: ' ||
                  list_filter(fields, lambda f: length(f.tag) != 3)[1].tag END,
        CASE WHEN len(list_filter(fields, lambda f: f.tag = '001')) > 1
             THEN '001 is not repeatable but occurs ' ||
                  len(list_filter(fields, lambda f: f.tag = '001')) || ' times' END,
        CASE WHEN marc_format(leader) = 'bibliographic'
              AND len(list_filter(fields, lambda f: f.tag = '245')) = 0
             THEN 'no 245 (title) field' END,
        CASE WHEN len(list_filter(fields, lambda f:
                        f.subfields IS NOT NULL AND len(f.subfields) = 0)) > 0
             THEN 'data field with no subfields' END
    ], lambda v: v IS NOT NULL);

-- ---------------------------------------------------------------------------
-- Text helpers shared by the mapping/crosswalk macros.
-- ---------------------------------------------------------------------------

-- Strip ISBD-style trailing punctuation (" /", " :", " ;", " =", ",", ".")
-- plus trailing whitespace.  Simplification: a single trailing period is
-- always stripped, so "U.S.A." becomes "U.S.A" — good enough for display
-- titles and headings, documented rather than special-cased.
CREATE OR REPLACE MACRO marc_trim_punct(s) AS
    rtrim(s, ' /:;=,.');

-- XML-escape a string for element content and attribute values.
CREATE OR REPLACE MACRO marc_xml_escape(s) AS
    replace(replace(replace(replace(s, '&', '&amp;'),
                            '<', '&lt;'),
                    '>', '&gt;'),
            '"', '&quot;');

-- ---------------------------------------------------------------------------
-- Fixed-field explosion: leader and 008 as STRUCTs (positions per the
-- published MARC 21 leader/008 layouts, 0-based in the comments).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_leader_struct(leader) AS {
    'record_length':       TRY_CAST(substr(leader, 1, 5) AS INTEGER),  -- LDR/00-04
    'status':              substr(leader, 6, 1),                       -- LDR/05
    'type':                substr(leader, 7, 1),                       -- LDR/06
    'bib_level':           substr(leader, 8, 1),                       -- LDR/07
    'control_type':        substr(leader, 9, 1),                      -- LDR/08
    'encoding':            marc_encoding_scheme(leader),               -- LDR/09
    'indicator_count':     substr(leader, 11, 1),                      -- LDR/10
    'subfield_code_count': substr(leader, 12, 1),                      -- LDR/11
    'base_address':        TRY_CAST(substr(leader, 13, 5) AS INTEGER), -- LDR/12-16
    'encoding_level':      substr(leader, 18, 1),                      -- LDR/17
    'cataloging_form':     substr(leader, 19, 1),                      -- LDR/18
    'multipart_level':     substr(leader, 20, 1)                       -- LDR/19
};

-- Books-material positions of 008 (008/18-34 for Leader/06 in a,t with
-- Leader/07 in a,c,d,m), per the published "008 - Books" layout.
CREATE OR REPLACE MACRO marc_008_books(v) AS {
    'illustrations':          marc_control_pos(v, 18, 4),
    'audience':               marc_control_pos(v, 22, 1),
    'form':                   marc_control_pos(v, 23, 1),
    'nature_of_contents':     marc_control_pos(v, 24, 4),
    'government_publication': marc_control_pos(v, 28, 1),
    'conference':             marc_control_pos(v, 29, 1),
    'festschrift':            marc_control_pos(v, 30, 1),
    'index':                  marc_control_pos(v, 31, 1),
    'literary_form':          marc_control_pos(v, 33, 1),
    'biography':              marc_control_pos(v, 34, 1)
};

-- All-materials positions (008/00-17, 35-39) plus the books sub-struct when
-- the leader says books; helper so marc_008_struct extracts the 008 once.
CREATE OR REPLACE MACRO marc_008_parts(v, is_books) AS {
    'date_entered':      marc_control_pos(v, 0, 6),
    'date_type':         marc_control_pos(v, 6, 1),
    'date1':             marc_control_pos(v, 7, 4),
    'date2':             marc_control_pos(v, 11, 4),
    'place':             marc_control_pos(v, 15, 3),
    'language':          marc_control_pos(v, 35, 3),
    'modified':          marc_control_pos(v, 38, 1),
    'cataloging_source': marc_control_pos(v, 39, 1),
    'books':             CASE WHEN is_books THEN marc_008_books(v) END
};

-- NULL when the record has no 008.
CREATE OR REPLACE MACRO marc_008_struct(leader, fields) AS
    CASE WHEN marc_control_field(fields, '008') IS NOT NULL
         THEN marc_008_parts(marc_control_field(fields, '008'),
                             marc_record_type(leader) IN ('a', 't')
                             AND marc_bib_level(leader) IN ('a', 'c', 'd', 'm'))
    END;

-- ---------------------------------------------------------------------------
-- QA report table macros over a whole file.
-- ---------------------------------------------------------------------------

-- Tag frequency: occurrences, records containing the tag, and the share of
-- records containing it.
