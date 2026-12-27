CREATE OR REPLACE MACRO marc_report_tags(path) AS TABLE
SELECT tag,
       count(*)                          AS "count",
       count(DISTINCT (file, record_no)) AS records_with,
       round(100.0 * count(DISTINCT (file, record_no)) /
             (SELECT count(*) FROM read_marc(path)), 1) AS pct_records
FROM marc_readfields(path)
GROUP BY tag
ORDER BY tag;

-- Subfield frequency within one tag.
CREATE OR REPLACE MACRO marc_report_subfields(path, tag_) AS TABLE
SELECT code,
       count(*)                          AS "count",
       count(DISTINCT (file, record_no)) AS records_with
FROM read_marc_subfields(path)
WHERE tag = tag_ AND code IS NOT NULL
GROUP BY code
ORDER BY code;

-- Per-record completeness.  The 0-100 score is a weighted sum: title 30,
-- author (1XX name) 15, subject (any 6XX) 15, ISBN 10, language (008/35-37 or
-- 041$a) 10, publication (260/264) 10, physical description (300) 10.
CREATE OR REPLACE MACRO marc_report_completeness(path) AS TABLE
SELECT file, record_no, control_number,
       has_title, has_author, has_subject, has_isbn,
       has_language, has_publication, has_physical,
       30 * has_title::INT + 15 * has_author::INT + 15 * has_subject::INT +
       10 * has_isbn::INT + 10 * has_language::INT +
       10 * has_publication::INT + 10 * has_physical::INT AS completeness
FROM (
    SELECT file, record_no, control_number,
           marc_subfield(fields, '245', 'a') IS NOT NULL              AS has_title,
           len(list_filter(fields, lambda f:
               f.tag IN ('100', '110', '111'))) > 0                   AS has_author,
           len(list_filter(fields, lambda f: f.tag LIKE '6%')) > 0    AS has_subject,
           len(marc_subfields(fields, '020', 'a')) > 0                AS has_isbn,
           coalesce(nullif(trim(marc_control_pos(
               marc_control_field(fields, '008'), 35, 3)), '') IS NOT NULL, false)
           OR len(marc_subfields(fields, '041', 'a')) > 0             AS has_language,
           len(list_filter(fields, lambda f:
               f.tag IN ('260', '264'))) > 0                          AS has_publication,
           len(marc_fields(fields, '300')) > 0                        AS has_physical
    FROM read_marc(path))
ORDER BY file, record_no;

-- One row per structural violation (records that pass produce no rows).
CREATE OR REPLACE MACRO marc_report_errors(path) AS TABLE
SELECT file, record_no, control_number,
       unnest(marc_validate(leader, fields)) AS violation
FROM read_marc(path)
ORDER BY file, record_no;

-- ---------------------------------------------------------------------------
-- FOLIO data-import preparation: expectations the FOLIO importer places on
-- incoming bibliographic records.  FOLIO reserves 999 ff (ind1='f', ind2='f')
-- for its own instance/SRS identifiers, matches on 001+003, and stores
-- records as UTF-8 (Leader/09 = 'a').
-- ---------------------------------------------------------------------------
