# name: test/sql/marc_folio.test
# description: FOLIO tandem macros — derive, spec conversion, link checking, match keys
# group: [marc]

require marc21

-- ---------------------------------------------------------------------------
-- marc_derive: drops system fields, resets Leader/05 to 'n'
-- ---------------------------------------------------------------------------

-- derive strips 001/003/005/035/999 and sets Leader/05 = 'n'
SELECT leader_after, has_001, has_999, field_count
FROM (
    SELECT d.leader AS leader_after,
           len(list_filter(d.fields, lambda f: f.tag = '001')) AS has_001,
           len(list_filter(d.fields, lambda f: f.tag = '999')) AS has_999,
           len(d.fields) AS field_count
    FROM (SELECT marc_derive(leader, fields) AS d
          FROM read_marc('test/data/sample_utf8.mrc') WHERE record_no = 1)
)
WHERE substr(leader_after, 6, 1) = 'n'
  AND has_001 = 0
  AND has_999 = 0;

-- derive preserves descriptive fields (245, 100, 650)
SELECT count(*) AS preserved
FROM (
    SELECT d.fields AS fields
    FROM (SELECT marc_derive(leader, fields) AS d
          FROM read_marc('test/data/sample_utf8.mrc') WHERE record_no = 1)
)
WHERE len(list_filter(fields, lambda f: f.tag IN ('100', '245', '650'))) > 0;

-- ---------------------------------------------------------------------------
-- marc_linkable: the rule table
-- ---------------------------------------------------------------------------

-- the table has the expected shape and row count
SELECT count(*) AS rule_count,
       count(DISTINCT bib_tag) AS distinct_bib_tags,
       bool_and(auto_link) AS all_auto_link
FROM marc_linkable();

-- 240 maps authority $t to bib $a
SELECT auth_tag, subfield_mods
FROM marc_linkable()
WHERE bib_tag = '240';

-- ---------------------------------------------------------------------------
-- marc_link_check: clean record returns empty list
-- ---------------------------------------------------------------------------

-- a record with no $0/$9 at all is clean
SELECT len(marc_link_check(fields)) AS problems
FROM read_marc('test/data/sample_utf8.mrc')
WHERE record_no = 1;

-- ---------------------------------------------------------------------------
-- marc_folio_match_key: normalizers
-- ---------------------------------------------------------------------------

-- 001 match key returns the control number
SELECT marc_folio_match_key(fields, '001') AS k
FROM read_marc('test/data/sample_utf8.mrc')
WHERE record_no = 1;

-- isbn match key returns a normalized ISBN-13 or NULL
SELECT marc_folio_match_key(fields, 'isbn') AS k
FROM read_marc('test/data/sample_utf8.mrc')
WHERE record_no = 1;

-- matchkey returns the composite key
SELECT marc_folio_match_key(fields, 'matchkey') AS k
FROM read_marc('test/data/sample_utf8.mrc')
WHERE record_no = 1;

-- unknown kind returns NULL
SELECT marc_folio_match_key(fields, 'bogus') IS NULL AS is_null
FROM read_marc('test/data/sample_utf8.mrc')
WHERE record_no = 1;

-- ---------------------------------------------------------------------------
-- marc_folio_spec_to_avram: spec conversion
-- ---------------------------------------------------------------------------

-- converts a minimal FOLIO spec to Avram shape
SELECT json_extract(
    marc_folio_spec_to_avram(
        '{"fields":[{"tag":"245","required":true,"repeatable":false,' ||
        '"indicators":[{"codes":["0","1"]},{"codes":["0"," "]}],' ||
        '"subfields":[{"code":"a","required":true}]}]}'
    ),
    '$.fields[0].tag'
) AS tag;

SELECT json_extract(
    marc_folio_spec_to_avram(
        '{"fields":[{"tag":"245","required":true,"repeatable":false,' ||
        '"indicators":[{"codes":["0","1"]},{"codes":["0"," "]}],' ||
        '"subfields":[{"code":"a","required":true}]}]}'
    ),
    '$.fields[0].required'
) AS required;
