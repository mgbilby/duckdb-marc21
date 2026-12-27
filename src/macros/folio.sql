-- ---------------------------------------------------------------------------
-- FOLIO tandem macros: dry-run emulation of FOLIO's declarative rule sets.
-- These encode FOLIO conventions (Apache-2.0, folio-org) as clean-room SQL
-- over rule *data* — no Java is translated or embedded.  They let a cataloger
-- answer "what would FOLIO do?" before a job runs, not after.  None of them
-- write to a tenant; output is always a value or a file.
--
--   marc_derive(leader, fields)              quickMARC "derive new record"
--   marc_folio_spec_to_avram(spec_json)      mod-record-specifications -> Avram
--   marc_linkable()                          mod-entities-links rule table
--   marc_link_check(fields)                  validate $0/$9 against the rules
--   marc_folio_match_key(fields, kind)       normalizer for match previews
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- marc_derive(leader, fields) -> STRUCT(leader, fields)
--
-- One-call new-record derivation matching quickMARC's "derive" action
-- (ui-quick-marc): copy an existing bib as the start of a new record.
-- Drops the fields FOLIO assigns on create — 001/003/005 (HRID, source,
-- transaction timestamp), 035 (system control numbers), and 999 (SRS/
-- instance linkage) — and resets Leader/05 (record status) to 'n' (new).
-- Everything else survives untouched, so the derived record is a genuine
-- starting point rather than a blank skeleton.
--
--     SELECT marc_derive(leader, fields) AS derived
--     FROM read_marc('bibs.mrc') WHERE record_no = 1;
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_derive(leader, fields) AS
    struct_pack(
        leader := substr(leader, 1, 5) || 'n' || substr(leader, 7),
        fields := marc_remove_fields(
                    marc_remove_fields(
                      marc_remove_fields(
                        marc_remove_fields(
                          marc_remove_fields(fields, '001'), '003'), '005'), '035'), '999')
    );

-- ---------------------------------------------------------------------------
-- marc_folio_spec_to_avram(spec_json) -> JSON
--
-- Convert a FOLIO mod-record-specifications document into the Avram subset
-- that marc_validate_avram consumes.  Carries required/repeatable flags,
-- indicator and subfield codes, and local fields, so one GET of the tenant
-- spec makes file validation match what quickMARC enforces at save time.
--
-- Expects the FOLIO specification shape:
--   {"fields": [{"tag": "245", "required": true, "repeatable": false,
--                "indicators": [{"codes": ["0","1"]}, {"codes": ["0"," "]}],
--                "subfields": [{"code": "a", "required": true}]}]}
-- Produces the Avram subset:
--   {"fields": [{"tag": "245", "required": true, "repeatable": false,
--                "ind1": ["0","1"], "ind2": ["0"," "],
--                "subfields": [{"code": "a", "required": true}]}]}
--
--     SELECT marc_folio_spec_to_avram(read_text('my-tenant-spec.json'));
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_folio_spec_to_avram(spec_json) AS
    (SELECT json_object('fields', json_group_array(field_json))
     FROM (
         SELECT json_object(
             'tag',        f.value->>'tag',
             'required',   coalesce(TRY_CAST(f.value->>'required' AS BOOLEAN), false),
             'repeatable', coalesce(TRY_CAST(f.value->>'repeatable' AS BOOLEAN), true),
             'ind1',       coalesce(f.value->'indicators'->0->'codes', json_array()),
             'ind2',       coalesce(f.value->'indicators'->1->'codes', json_array()),
             'subfields',  coalesce(
                 (SELECT json_group_array(
                     json_object(
                         'code',       s.value->>'code',
                         'required',   coalesce(TRY_CAST(s.value->>'required' AS BOOLEAN), false),
                         'repeatable', coalesce(TRY_CAST(s.value->>'repeatable' AS BOOLEAN), true)
                     )
                 ) FROM json_each(f.value->'subfields') AS s),
                 json_array()
             )
         ) AS field_json
         FROM json_each(spec_json::JSON->'fields') AS f
     ))::JSON;

-- ---------------------------------------------------------------------------
-- marc_linkable() -> TABLE
--
-- The instance-authority linking rule table from mod-entities-links
-- (instance-authority.json), embedded as data.  Each row names a bib field
-- that can carry an authority link, the matching authority field, the
-- authority subfields allowed to appear, any subfield modifications
-- (authority $t maps to bib $a on a 240/630/730/740/830), and whether
-- auto-linking is enabled for the pair.
--
-- Columns: bib_tag, auth_tag, auth_subfields, subfield_mods, auto_link.
-- `subfield_mods` is a list of [auth_code, bib_code] pairs.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_linkable() AS TABLE
    SELECT * FROM (VALUES
        ('100', '100', ['a','b','c','d','j','q'],       [],             true),
        ('110', '110', ['a','b','c','d','g','n'],       [],             true),
        ('111', '111', ['a','c','d','e','g','n','q'],   [],             true),
        ('130', '100', ['a','b','c','d','f','g','k','l','n','p','t'], [], true),
        ('240', '100', ['a','t'],                       [['t','a']],    true),
        ('600', '100', ['a','b','c','d','j','q','t'],   [],             true),
        ('610', '110', ['a','b','c','d','g','n','t'],   [],             true),
        ('611', '111', ['a','c','d','e','g','n','q','t'], [],           true),
        ('630', '100', ['a','t'],                       [['t','a']],    true),
        ('650', '150', ['a','b','x','y','z'],           [],             true),
        ('651', '151', ['a','x','y','z'],               [],             true),
        ('655', '155', ['a','x','y','z'],               [],             true),
        ('700', '100', ['a','b','c','d','j','q','t'],   [],             true),
        ('710', '110', ['a','b','c','d','g','n','t'],   [],             true),
        ('711', '111', ['a','c','d','e','g','n','q','t'], [],           true),
        ('730', '100', ['a','t'],                       [['t','a']],    true),
        ('740', '100', ['a','t'],                       [['t','a']],    true),
        ('800', '100', ['a','b','c','d','j','q','t'],   [],             true),
        ('810', '110', ['a','b','c','d','g','n','t'],   [],             true),
        ('811', '111', ['a','c','d','e','g','n','q','t'], [],           true),
        ('830', '100', ['a','t'],                       [['t','a']],    true)
    ) AS t(bib_tag, auth_tag, auth_subfields, subfield_mods, auto_link);

-- ---------------------------------------------------------------------------
-- marc_link_check(fields) -> LIST(VARCHAR)
--
-- Audit a record's authority linkage against the marc_linkable rule table.
-- Returns one human-readable violation string per problem found:
--
--   - a $9 (authority UUID) on a field that is not linkable at all
--   - a $0 (natural id) without a matching $9, or vice versa
--
-- Empty list = the record's authority linkage is clean per the rule table.
-- Subfield-allowed-set checking requires the rule row as a parameter
-- (DuckDB lambdas cannot hold subqueries); see marc_linkable() for the data.
--
--     SELECT record_no, unnest(marc_link_check(fields)) AS problem
--     FROM read_marc('bibs.mrc');
-- ---------------------------------------------------------------------------

-- The linkable bib tags as a constant list (kept in sync with marc_linkable).
-- DuckDB scalar macros cannot hold subqueries inside lambda bodies, so the
-- tag list is embedded here rather than selected from the table function.
CREATE OR REPLACE MACRO marc_linkable_tags() AS
    ['100','110','111','130','240','600','610','611','630','650','651','655',
     '700','710','711','730','740','800','810','811','830'];

CREATE OR REPLACE MACRO marc_link_check(fields) AS
    list_filter(
        flatten(list_transform(fields, lambda f:
            CASE WHEN f.subfields IS NULL THEN []
            ELSE
                (CASE WHEN (list_contains(list_transform(f.subfields, lambda s: s.code), '0')
                            OR list_contains(list_transform(f.subfields, lambda s: s.code), '9'))
                           AND NOT list_contains(marc_linkable_tags(), f.tag)
                       THEN ['field ' || f.tag || ' carries authority linkage ($0/$9) but is not a linkable field']
                       ELSE [] END)
                ||
                (CASE WHEN list_contains(marc_linkable_tags(), f.tag)
                           AND list_contains(list_transform(f.subfields, lambda s: s.code), '0')
                           AND NOT list_contains(list_transform(f.subfields, lambda s: s.code), '9')
                       THEN ['field ' || f.tag || ' has $0 but no $9']
                       WHEN list_contains(marc_linkable_tags(), f.tag)
                           AND list_contains(list_transform(f.subfields, lambda s: s.code), '9')
                           AND NOT list_contains(list_transform(f.subfields, lambda s: s.code), '0')
                       THEN ['field ' || f.tag || ' has $9 but no $0']
                       ELSE [] END)
            END
        )),
        lambda p: p IS NOT NULL
    );

-- ---------------------------------------------------------------------------
-- marc_folio_match_key(fields, kind) -> VARCHAR
--
-- The normalizer a match profile applies to one record, for dry-run match
-- previews.  kind selects the criterion, mirroring mod-di-converter-storage
-- match profiles:
--
--   '001'      exact 001 control number
--   '035'      first 035 $a with the (prefix) stripped
--   'isbn'     first 020 $a normalized to ISBN-13
--   'oclc'     first 035 $a normalized as an OCLC number
--   'lccn'     first 010 $a normalized as an LCCN
--   'matchkey' the composite title+ISBN+date key (marc_matchkey)
--
-- Returns NULL when the record has no value for the chosen criterion.
--
--     SELECT marc_folio_match_key(fields, 'isbn') FROM read_marc('in.mrc');
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_folio_match_key(fields, kind) AS
    CASE kind
        WHEN '001'      THEN marc_control_field(fields, '001')
        WHEN '035'      THEN (SELECT regexp_replace(v, '^\([A-Za-z]+\)\s*', '')
                              FROM unnest(marc_subfields(fields, '035', 'a')) AS t(v)
                              LIMIT 1)
        WHEN 'isbn'     THEN (SELECT marc_isbn13(v)
                              FROM unnest(marc_subfields(fields, '020', 'a')) AS t(v)
                              LIMIT 1)
        WHEN 'oclc'     THEN (SELECT marc_oclc(v)
                              FROM unnest(marc_subfields(fields, '035', 'a')) AS t(v)
                              LIMIT 1)
        WHEN 'lccn'     THEN (SELECT marc_lccn(v)
                              FROM unnest(marc_subfields(fields, '010', 'a')) AS t(v)
                              LIMIT 1)
        WHEN 'matchkey' THEN marc_matchkey(fields)
        ELSE NULL
    END;

-- ---------------------------------------------------------------------------
-- marc_folio_match_preview(incoming_path, existing_path, kind) -> TABLE
--
-- Full match-profile dry run: join two files on a match criterion and
-- report per incoming record whether it would MATCH, MULTI-MATCH, or
-- NO-MATCH before the import job is submitted.
--
-- kind selects the normalizer (see marc_folio_match_key): '001', '035',
-- 'isbn', 'oclc', 'lccn', 'matchkey'.
--
-- Returns one row per incoming record:
--   record_no     the incoming record's position
--   incoming_key  the normalized key from the incoming record
--   match_count   how many existing records share that key (0 = NO-MATCH)
--   verdict       'MATCH' (1), 'MULTI-MATCH' (>1), 'NO-MATCH' (0),
--                 or 'NO-KEY' when the incoming record has no value
--   existing_record_nos  list of matching existing record positions
--
--     SELECT * FROM marc_folio_match_preview('incoming.mrc', 'existing.mrc', 'isbn');
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_folio_match_preview(incoming_path, existing_path, kind) AS TABLE
    WITH incoming AS (
        SELECT record_no,
               marc_folio_match_key(fields, kind) AS ikey
        FROM read_marc(incoming_path)
    ),
    existing AS (
        SELECT record_no,
               marc_folio_match_key(fields, kind) AS ekey
        FROM read_marc(existing_path)
        WHERE marc_folio_match_key(fields, kind) IS NOT NULL
    ),
    joined AS (
        SELECT i.record_no,
               i.ikey AS incoming_key,
               count(e.record_no) AS match_count,
               list(e.record_no ORDER BY e.record_no) AS existing_record_nos
        FROM incoming AS i
        LEFT JOIN existing AS e ON i.ikey = e.ekey
        GROUP BY i.record_no, i.ikey
    )
    SELECT record_no,
           incoming_key,
           match_count,
           CASE
               WHEN incoming_key IS NULL THEN 'NO-KEY'
               WHEN match_count = 0 THEN 'NO-MATCH'
               WHEN match_count = 1 THEN 'MATCH'
               ELSE 'MULTI-MATCH'
           END AS verdict,
           existing_record_nos
    FROM joined
    ORDER BY record_no;

-- ---------------------------------------------------------------------------
-- marc_folio_map(rules_json, leader, fields) -> JSON
--
-- A mapping-rules engine that interprets FOLIO's marc_bib_rules.json shape
-- (mod-source-record-manager) instead of the fixed marc_instance
-- approximation.  Given the tenant's actual rules — the default 28k-line
-- marc_bib_rules.json or a customized GET /mapping-rules response — produce
-- the instance JSON those rules would generate, for dry-run drift auditing.
--
-- Supported condition functions:
--   char_select       substring by 0-based from/to
--   trim_punctuation  strip trailing , ; : / =
--   remove_ending_punc  strip trailing . , ; :
--   trim              strip leading/trailing whitespace
--   uppercase         convert to upper case
--   lowercase         convert to lower case
--   replace           string replacement (find/replace)
--   constant          emit a fixed string value
--
-- Reference-data functions (set_instance_type_id_by_name,
-- set_identifier_type_id_by_name) emit the name plus a
-- 'needs_reference_data' marker — the output is an audit artifact,
-- never written back to the tenant.
--
-- Not yet implemented: concat_subfields_by_name, set_deleted,
-- set_instance_type_id (non-_by_name), contributor type text,
-- publication range, suppress_from_discovery, staff_suppress.
-- Unknown conditions pass through the original value unchanged.
--
-- Rules JSON shape (simplified from marc_bib_rules.json):
--   [{"tag": "245", "target": "title", "subfield": ["a"],
--     "rules": [{"conditions": [{"type": "trim_punctuation"}]}]}]
--
--     SELECT marc_folio_map(read_text('rules.json'), leader, fields)
--     FROM read_marc('bibs.mrc') WHERE record_no = 1;
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_folio_map(rules_json, leader, fields) AS
    (SELECT json_group_object(target, value)
     FROM (
         SELECT r.value->>'target' AS target,
                (SELECT
                    CASE
                        WHEN cond.value->>'type' = 'char_select'
                        THEN substr(sf.value,
                                    coalesce(TRY_CAST(cond.value->>'from' AS INTEGER), 0) + 1,
                                    coalesce(TRY_CAST(cond.value->>'to' AS INTEGER), 9999) -
                                    coalesce(TRY_CAST(cond.value->>'from' AS INTEGER), 0))
                        WHEN cond.value->>'type' = 'trim_punctuation'
                        THEN trim(regexp_replace(sf.value, '[\s,;:/=]+$', ''))
                        WHEN cond.value->>'type' = 'remove_ending_punc'
                        THEN trim(regexp_replace(sf.value, '[.,;:]+$', ''))
                        WHEN cond.value->>'type' = 'trim'
                        THEN trim(sf.value)
                        WHEN cond.value->>'type' = 'uppercase'
                        THEN upper(sf.value)
                        WHEN cond.value->>'type' = 'lowercase'
                        THEN lower(sf.value)
                        WHEN cond.value->>'type' = 'replace'
                        THEN replace(sf.value,
                                     cond.value->>'find',
                                     cond.value->>'replace')
                        WHEN cond.value->>'type' = 'constant'
                        THEN cond.value->>'value'
                        WHEN cond.value->>'type' LIKE 'set_%_id_by_name'
                        THEN cond.value->>'value' || ' [needs_reference_data]'
                        ELSE sf.value
                    END
                 FROM unnest(marc_subfields(fields, r.value->>'tag',
                                             coalesce(r.value->'subfield'->>0,
                                                      r.value->>'subfield',
                                                      'a'))) AS sf(value),
                      json_each(r.value->'rules') AS rule,
                      json_each(rule.value->'conditions') AS cond
                 WHERE sf.value IS NOT NULL
                 LIMIT 1
                ) AS value
         FROM json_each(rules_json::JSON) AS r
         WHERE r.value->>'target' IS NOT NULL
           AND r.value->>'tag' IS NOT NULL
     )
     WHERE target IS NOT NULL AND value IS NOT NULL);

-- ---------------------------------------------------------------------------
-- marc_inventory_to_marc(instance_json) -> STRUCT(leader, fields)
--
-- Generate a MARC record from a FOLIO inventory instance JSON document,
-- following the mod-data-export rulesDefault.json conventions.  This covers
-- the FOLIO-source instances that have no SRS record to copy — the gap that
-- "read SRS and write a file" cannot reach.
--
-- Maps (from rulesDefault.json conventions):
--   $.hrid                       -> 001
--   $.title                      -> 245 $a
--   $.contributors[].name        -> 100 (primary) / 700 (others) $a
--   $.identifiers[].value        -> 020/022/010 $a (by type)
--   $.publication[].place        -> 264 _1 $a (one per publication)
--   $.publication[].publisher    -> 264 _1 $b
--   $.publication[].dateOfPublication -> 264 _1 $c
--   $.languages[]                -> 041 $a
--   $.subjects[]                 -> 650 $a
--   $.source                     -> 040 $a
--   Leader: 00000nam a2200000   4500
--
--     SELECT marc_inventory_to_marc(instance_json)
--     FROM read_json('instances.json');
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_inventory_to_marc(instance_json) AS
    (SELECT struct_pack(
        leader := '00000nam a2200000   4500',
        fields := (
            SELECT list(field_struct ORDER BY sort_key)
            FROM (
                -- 001 from hrid
                SELECT 1 AS sort_key,
                       struct_pack(tag := '001', ind1 := NULL, ind2 := NULL,
                                   value := json_extract_string(jj, '$.hrid'),
                                   subfields := NULL) AS field_struct
                WHERE json_extract(jj, '$.hrid') IS NOT NULL

                UNION ALL

                -- 100/700 from ALL contributors
                SELECT 10 + TRY_CAST(c.key AS INTEGER) AS sort_key,
                       struct_pack(
                           tag := CASE WHEN json_extract_string(c.value, '$.primary') = 'true'
                                       THEN '100' ELSE '700' END,
                           ind1 := '1', ind2 := ' ',
                           value := NULL,
                           subfields := [struct_pack(code := 'a',
                                      value := json_extract_string(c.value, '$.name'))]
                       ) AS field_struct
                FROM json_each(json_extract(jj, '$.contributors')) AS c
                WHERE json_extract(c.value, '$.name') IS NOT NULL

                UNION ALL

                -- 245 from title
                SELECT 20 AS sort_key,
                       struct_pack(tag := '245', ind1 := '0', ind2 := '0',
                                   value := NULL,
                                   subfields := [struct_pack(code := 'a',
                                              value := json_extract_string(jj, '$.title'))]) AS field_struct
                WHERE json_extract(jj, '$.title') IS NOT NULL

                UNION ALL

                -- 264 _1 from ALL publications
                SELECT 30 + TRY_CAST(p.key AS INTEGER) AS sort_key,
                       struct_pack(tag := '264', ind1 := ' ', ind2 := '1',
                                   value := NULL,
                                   subfields := list_filter([
                                       CASE WHEN json_extract(p.value, '$.place') IS NOT NULL
                                            THEN struct_pack(code := 'a',
                                              value := json_extract_string(p.value, '$.place')) END,
                                       CASE WHEN json_extract(p.value, '$.publisher') IS NOT NULL
                                            THEN struct_pack(code := 'b',
                                              value := json_extract_string(p.value, '$.publisher')) END,
                                       CASE WHEN json_extract(p.value, '$.dateOfPublication') IS NOT NULL
                                            THEN struct_pack(code := 'c',
                                              value := json_extract_string(p.value, '$.dateOfPublication')) END
                                   ], lambda s: s IS NOT NULL)) AS field_struct
                FROM json_each(json_extract(jj, '$.publication')) AS p
                WHERE json_extract(p.value, '$.place') IS NOT NULL
                   OR json_extract(p.value, '$.publisher') IS NOT NULL
                   OR json_extract(p.value, '$.dateOfPublication') IS NOT NULL

                UNION ALL

                -- 041 from ALL languages
                SELECT 40 + TRY_CAST(l.key AS INTEGER) AS sort_key,
                       struct_pack(tag := '041', ind1 := ' ', ind2 := ' ',
                                   value := NULL,
                                   subfields := [struct_pack(code := 'a',
                                              value := json_extract_string(l.value, '$'))]) AS field_struct
                FROM json_each(json_extract(jj, '$.languages')) AS l
                WHERE json_extract(l.value, '$') IS NOT NULL

                UNION ALL

                -- 650 from ALL subjects
                SELECT 50 + TRY_CAST(s.key AS INTEGER) AS sort_key,
                       struct_pack(tag := '650', ind1 := ' ', ind2 := '0',
                                   value := NULL,
                                   subfields := [struct_pack(code := 'a',
                                              value := json_extract_string(s.value, '$'))]) AS field_struct
                FROM json_each(json_extract(jj, '$.subjects')) AS s
                WHERE json_extract(s.value, '$') IS NOT NULL

                UNION ALL

                -- 020/022/010 from identifiers by type
                SELECT 60 + TRY_CAST(i.key AS INTEGER) AS sort_key,
                       struct_pack(
                           tag := CASE json_extract_string(i.value, '$.identifierTypeId')
                                      WHEN 'isbn' THEN '020'
                                      WHEN 'issn' THEN '022'
                                      WHEN 'lccn' THEN '010'
                                      ELSE '020' END,
                           ind1 := ' ', ind2 := ' ',
                           value := NULL,
                           subfields := [struct_pack(code := 'a',
                                      value := json_extract_string(i.value, '$.value'))]
                       ) AS field_struct
                FROM json_each(json_extract(jj, '$.identifiers')) AS i
                WHERE json_extract(i.value, '$.value') IS NOT NULL

                UNION ALL

                -- 040 from source
                SELECT 70 AS sort_key,
                       struct_pack(tag := '040', ind1 := ' ', ind2 := ' ',
                                   value := NULL,
                                   subfields := [struct_pack(code := 'a',
                                              value := json_extract_string(jj, '$.source'))]) AS field_struct
                WHERE json_extract(jj, '$.source') IS NOT NULL
            )
        )
    )
    FROM (SELECT instance_json::JSON AS jj));

-- ---------------------------------------------------------------------------
-- marc_link_check_subfields(fields) -> TABLE
--
-- Subfield allowed-set validation against the marc_linkable rule table.
-- This is a TABLE macro (not a scalar) because DuckDB scalar macros cannot
-- hold subqueries inside lambda bodies — the join against marc_linkable()
-- needs to happen at the query level, not inside a list_transform.
--
-- Returns one row per violation:
--   tag        the bib field tag
--   code       the subfield code that violates the rule
--   auth_tag   the authority field it should link to
--   problem    human-readable description
--
-- Excludes $0/$9 (linkage subfields) and subfield-modification sources
-- (e.g. authority $t on a 240 maps to bib $a).
--
--     SELECT * FROM marc_link_check_subfields(fields)
--     FROM read_marc('bibs.mrc');
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_link_check_subfields(fields) AS TABLE
    SELECT f.tag AS tag,
           s.code AS code,
           r.auth_tag AS auth_tag,
           'field ' || f.tag || ' $' || s.code ||
           ' is not in the allowed subfields for linking to ' || r.auth_tag AS problem
    FROM unnest(fields) AS f,
         unnest(f.subfields) AS s,
         marc_linkable() AS r
    WHERE r.bib_tag = f.tag
      AND f.subfields IS NOT NULL
      AND s.code NOT IN ('0', '9')
      AND NOT list_contains(r.auth_subfields, s.code)
      AND s.code NOT IN (
          SELECT m[1] FROM unnest(r.subfield_mods) AS m
      );

CREATE OR REPLACE MACRO marc_folio_check(leader, fields) AS
    list_filter([
        CASE WHEN len(list_filter(fields, lambda f: f.tag = '001')) = 0
             THEN 'no 001: FOLIO data import uses 001 as the incoming record identifier' END,
        CASE WHEN len(list_filter(fields, lambda f: f.tag = '001')) > 0
              AND len(list_filter(fields, lambda f: f.tag = '003')) = 0
             THEN '001 without 003: FOLIO qualifies the 001 control number by the 003 source' END,
        CASE WHEN len(list_filter(fields, lambda f:
                        f.tag = '999' AND f.ind1 = 'f' AND f.ind2 = 'f')) > 0
             THEN '999 ff present: FOLIO reserves 999 ff for its own instance/SRS identifiers' END,
        CASE WHEN substr(leader, 10, 1) != 'a'
             THEN 'leader/09 is not ''a'': FOLIO expects UTF-8 encoded records' END
    ], lambda v: v IS NOT NULL);

-- ---------------------------------------------------------------------------
-- Inventory mapping: a FOLIO-instance-shaped STRUCT built from the MARC 21
-- field definitions (modeled on FOLIO's default bib-to-instance mapping).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_instance(leader, fields) AS {
    'title': nullif(marc_trim_punct(concat_ws(' ',
                 marc_subfield(fields, '245', 'a'),
                 marc_subfield(fields, '245', 'b'),
                 marc_subfield(fields, '245', 'c'))), ''),
    'contributors': list_filter(
        list_transform(
            list_filter(fields, lambda f:
                f.tag IN ('100', '110', '111', '700', '710', '711')
                AND f.subfields IS NOT NULL),
            lambda f: marc_trim_punct(
                list_filter(f.subfields, lambda s: s.code = 'a')[1].value)),
        lambda v: v IS NOT NULL),
    'identifiers':
        list_transform(marc_subfields(fields, '010', 'a'),
                       lambda v: {'type': 'lccn', 'value': trim(v)}) ||
        list_transform(marc_subfields(fields, '020', 'a'),
                       lambda v: {'type': 'isbn', 'value': v}) ||
        list_transform(marc_subfields(fields, '022', 'a'),
                       lambda v: {'type': 'issn', 'value': v}) ||
        list_transform(marc_subfields(fields, '035', 'a'),
                       lambda v: {'type': 'system-control-number', 'value': v}),
    'publication': {
        'place': marc_trim_punct(coalesce(marc_subfield(fields, '260', 'a'),
                                          marc_subfield(fields, '264', 'a'))),
        'publisher': marc_trim_punct(coalesce(marc_subfield(fields, '260', 'b'),
                                              marc_subfield(fields, '264', 'b'))),
        'date': marc_trim_punct(coalesce(marc_subfield(fields, '260', 'c'),
                                         marc_subfield(fields, '264', 'c')))
    },
    'languages': list_filter(
        [nullif(trim(marc_control_pos(marc_control_field(fields, '008'), 35, 3)), '')]
        || marc_subfields(fields, '041', 'a'),
        lambda v: v IS NOT NULL),
    'subjects': list_filter(
        list_transform(
            list_filter(fields, lambda f: f.tag LIKE '6%' AND f.subfields IS NOT NULL),
            lambda f: marc_trim_punct(
                list_filter(f.subfields, lambda s: s.code = 'a')[1].value)),
        lambda v: v IS NOT NULL),
    'edition': marc_trim_punct(marc_subfield(fields, '250', 'a')),
    'physical_description': marc_trim_punct(marc_subfield(fields, '300', 'a'))
};

-- ---------------------------------------------------------------------------
-- Crosswalks: Dublin Core (per the LC MARC-to-DC crosswalk's field mapping)
-- and a simple well-formed MODS XML rendering.
-- ---------------------------------------------------------------------------

-- MODS typeOfResource vocabulary from Leader/06 (also used as the DC type).

