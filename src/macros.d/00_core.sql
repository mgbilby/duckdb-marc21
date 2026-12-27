-- Macros registered at LOAD time.  Everything here is pure SQL over the two
-- Rust table functions, which keeps phase one free of nested-vector FFI.

-- ---------------------------------------------------------------------------
-- marc_readfields(path): one row per field.
--   control fields  -> subfields NULL, control_value populated
--   data fields     -> subfields LIST(STRUCT(code, value)), control_value NULL
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_readfields(path) AS TABLE
SELECT
    record_no,
    file,
    control_number,
    any_value(leader)                                            AS leader,
    field_no,
    any_value(tag)                                               AS tag,
    any_value(ind1)                                              AS ind1,
    any_value(ind2)                                              AS ind2,
    any_value(value) FILTER (WHERE code IS NULL)                 AS control_value,
    CASE WHEN count(code) = 0 THEN NULL
         ELSE list(struct_pack(code := code, value := value) ORDER BY subfield_no)
                  FILTER (WHERE code IS NOT NULL)
    END                                                          AS subfields
FROM read_marc_subfields(path)
GROUP BY record_no, file, control_number, field_no
ORDER BY file, record_no, field_no;

-- ---------------------------------------------------------------------------
-- Leader / control-field position helpers.  Positions are 0-based to match
-- the MARC 21 documentation ("Leader/06", "008/35-37").
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_leader_pos(leader, pos)             AS substr(leader, pos + 1, 1);
CREATE OR REPLACE MACRO marc_control_pos(val, start_pos, len)    AS substr(val, start_pos + 1, len);
CREATE OR REPLACE MACRO marc_record_type(leader)                 AS substr(leader, 7, 1);   -- Leader/06
CREATE OR REPLACE MACRO marc_bib_level(leader)                   AS substr(leader, 8, 1);   -- Leader/07
CREATE OR REPLACE MACRO marc_encoding_scheme(leader)             AS
    CASE substr(leader, 10, 1) WHEN 'a' THEN 'utf8' ELSE 'marc8' END;                     -- Leader/09

-- ---------------------------------------------------------------------------
-- Navigation over the nested `fields` column produced by read_marc().
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_fields(fields, tag_) AS
    list_filter(fields, lambda f: f.tag = tag_);

CREATE OR REPLACE MACRO marc_subfields(fields, tag_, code_) AS
    list_transform(
        list_filter(
            flatten(list_transform(
                list_filter(fields, lambda f: f.tag = tag_ AND f.subfields IS NOT NULL),
                lambda f: f.subfields)),
            lambda s: s.code = code_),
        lambda s: s.value);

CREATE OR REPLACE MACRO marc_subfield(fields, tag_, code_) AS
    marc_subfields(fields, tag_, code_)[1];

CREATE OR REPLACE MACRO marc_control_field(fields, tag_) AS
    list_transform(list_filter(fields, lambda f: f.tag = tag_), lambda f: f.value)[1];

-- Convenience: a field's subfields concatenated in order, MarcEdit-breaker style ("$aTitle :$bsub /").
CREATE OR REPLACE MACRO marc_fieldbreak(f) AS
    '=' || f.tag || '  ' ||
    CASE WHEN f.subfields IS NULL
         THEN f.value
         ELSE replace(f.ind1, ' ', '\') || replace(f.ind2, ' ', '\') ||
              list_aggregate(list_transform(f.subfields, lambda s: '$' || s.code || s.value), 'string_agg', '')
    END;

-- ---------------------------------------------------------------------------
-- Phase 2/3 macros.
-- ---------------------------------------------------------------------------

-- Structural validation of one record's leader + fields.  Returns a LIST of
-- human-readable violations; an empty list means the record passes.  This is
-- the structural core of marc_validate; validation against a full Avram
-- schema (field repeatability, fixed-position vocabularies) layers on top.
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
        CASE WHEN len(list_filter(fields, lambda f: f.tag = '245')) = 0
             THEN 'no 245 (title) field' END,
        CASE WHEN len(list_filter(fields, lambda f:
                        f.subfields IS NOT NULL AND len(f.subfields) = 0)) > 0
             THEN 'data field with no subfields' END
    ], lambda v: v IS NOT NULL);

-- Whole-record breaker rendering (one text block per record).
CREATE OR REPLACE MACRO marc_recordbreak(leader, fields) AS
    '=LDR  ' || leader || chr(10) ||
    list_aggregate(
        list_transform(fields, lambda f: marc_fieldbreak(f)),
        'string_agg', chr(10));

-- Nested readers over the text formats, mirroring read_marc()/marc_readfields().
CREATE OR REPLACE MACRO marc_readfieldsxml(path) AS TABLE
SELECT record_no, file, control_number,
       any_value(leader) AS leader, field_no,
       any_value(tag) AS tag, any_value(ind1) AS ind1, any_value(ind2) AS ind2,
       any_value(value) FILTER (WHERE code IS NULL) AS control_value,
       CASE WHEN count(code) = 0 THEN NULL
            ELSE list(struct_pack(code := code, value := value) ORDER BY subfield_no)
                     FILTER (WHERE code IS NOT NULL)
       END AS subfields
FROM read_marcxml(path)
GROUP BY record_no, file, control_number, field_no
ORDER BY file, record_no, field_no;

CREATE OR REPLACE MACRO marc_readnestedxml(path) AS TABLE
SELECT record_no, file, control_number, leader,
       list(struct_pack(tag := tag, ind1 := ind1, ind2 := ind2,
                        value := control_value, subfields := subfields)
            ORDER BY field_no) AS fields
FROM marc_readfieldsxml(path)
GROUP BY record_no, file, control_number, leader
ORDER BY record_no;

CREATE OR REPLACE MACRO marc_readfieldsbreaker(path) AS TABLE
SELECT record_no, file, control_number,
       any_value(leader) AS leader, field_no,
       any_value(tag) AS tag, any_value(ind1) AS ind1, any_value(ind2) AS ind2,
       any_value(value) FILTER (WHERE code IS NULL) AS control_value,
       CASE WHEN count(code) = 0 THEN NULL
            ELSE list(struct_pack(code := code, value := value) ORDER BY subfield_no)
                     FILTER (WHERE code IS NOT NULL)
       END AS subfields
FROM read_marc_breaker(path)
GROUP BY record_no, file, control_number, field_no
ORDER BY file, record_no, field_no;

CREATE OR REPLACE MACRO marc_readnestedbreaker(path) AS TABLE
SELECT record_no, file, control_number, leader,
       list(struct_pack(tag := tag, ind1 := ind1, ind2 := ind2,
                        value := control_value, subfields := subfields)
            ORDER BY field_no) AS fields
FROM marc_readfieldsbreaker(path)
GROUP BY record_no, file, control_number, leader
ORDER BY record_no;

CREATE OR REPLACE MACRO marc_readfieldsjson(path) AS TABLE
SELECT record_no, file, control_number,
       any_value(leader) AS leader, field_no,
       any_value(tag) AS tag, any_value(ind1) AS ind1, any_value(ind2) AS ind2,
       any_value(value) FILTER (WHERE code IS NULL) AS control_value,
       CASE WHEN count(code) = 0 THEN NULL
            ELSE list(struct_pack(code := code, value := value) ORDER BY subfield_no)
                     FILTER (WHERE code IS NOT NULL)
       END AS subfields
FROM read_marcjson(path)
GROUP BY record_no, file, control_number, field_no
ORDER BY file, record_no, field_no;

CREATE OR REPLACE MACRO marc_readnestedjson(path) AS TABLE
SELECT record_no, file, control_number, leader,
       list(struct_pack(tag := tag, ind1 := ind1, ind2 := ind2,
                        value := control_value, subfields := subfields)
            ORDER BY field_no) AS fields
FROM marc_readfieldsjson(path)
GROUP BY record_no, file, control_number, leader
ORDER BY record_no;

-- ---------------------------------------------------------------------------
-- Record format from Leader/06 (MARC 21 family of formats):
--   z              -> authority
--   u, v, x, y     -> holdings
--   w              -> classification
--   q              -> community information
--   a-t otherwise  -> bibliographic (a c d e f g i j k m o p r t; unknown
--                     codes are treated as bibliographic too, matching the
--                     reader's permissiveness)
