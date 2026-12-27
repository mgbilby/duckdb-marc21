CREATE OR REPLACE MACRO marc_summary(path) AS TABLE
WITH per_record AS (
    SELECT file, record_no,
           count(DISTINCT field_no)  AS fields,
           count(*)                  AS subfields,
           count(DISTINCT tag)       AS distinct_tags,
           any_value(leader)         AS leader
    FROM read_marc_subfields(path)
    GROUP BY file, record_no)
SELECT count(*)                                   AS records,
       count(DISTINCT file)                       AS files,
       sum(fields)                                AS total_fields,
       sum(subfields)                             AS total_subfields,
       min(fields)                                AS min_fields,
       max(fields)                                AS max_fields,
       round(avg(fields), 2)                      AS mean_fields,
       round(stddev_samp(fields), 2)              AS stddev_fields,
       min(subfields)                             AS min_subfields,
       max(subfields)                             AS max_subfields,
       round(avg(subfields), 2)                   AS mean_subfields,
       round(stddev_samp(subfields), 2)           AS stddev_subfields,
       round(avg(distinct_tags), 2)               AS mean_distinct_tags,
       sum(CASE WHEN marc_encoding_scheme(leader) = 'marc8' THEN 1 ELSE 0 END) AS marc8_records
FROM per_record;

CREATE OR REPLACE MACRO marc_summary_fields(path) AS TABLE
WITH s AS (SELECT * FROM read_marc_subfields(path)),
rec_tag AS (
    SELECT file, record_no, tag,
           count(DISTINCT field_no) AS occurrences,
           count(*)                 AS subfields
    FROM s GROUP BY file, record_no, tag),
total AS (SELECT count(DISTINCT (file, record_no)) AS records FROM s)
SELECT tag,
       sum(occurrences)                                          AS total_occurrences,
       count(*)                                                  AS records_with,
       round(100.0 * count(*) / (SELECT records FROM total), 1)  AS pct_records,
       min(occurrences)                                          AS min_per_record,
       max(occurrences)                                          AS max_per_record,
       round(avg(occurrences), 2)                                AS mean_per_record,
       round(stddev_samp(occurrences), 2)                        AS stddev_per_record,
       round(sum(subfields) / sum(occurrences)::DOUBLE, 2)       AS mean_subfields_per_field
FROM rec_tag GROUP BY tag ORDER BY tag;

CREATE OR REPLACE MACRO marc_summary_subfields(path, tag_) AS TABLE
SELECT code,
       count(*)                                  AS occurrences,
       count(DISTINCT (file, record_no))         AS records_with,
       min(strlen(value))                        AS min_len,
       max(strlen(value))                        AS max_len,
       round(avg(strlen(value)), 1)              AS mean_len,
       round(stddev_samp(strlen(value)), 1)      AS stddev_len
FROM read_marc_subfields(path)
WHERE tag = tag_ AND code IS NOT NULL
GROUP BY code ORDER BY code;

-- ---------------------------------------------------------------------------
-- Remote retrieval conveniences.  Both build endpoint URLs for read_marcxml,
-- whose parser extracts MARC records from SRU searchRetrieve and OAI-PMH
-- ListRecords envelopes (deleted-record stubs yield no rows).  Requires a
-- filesystem extension for the URL scheme (LOAD httpfs).  Single response
-- page per call: pass maximum_records / a resumptionToken-bearing URL for
-- paging.
-- ---------------------------------------------------------------------------
