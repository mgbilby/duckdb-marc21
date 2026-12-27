CREATE OR REPLACE MACRO marc_uris(fields) AS
    flatten(list_transform(
        list_filter(fields, lambda f: f.subfields IS NOT NULL),
        lambda f: list_transform(
            list_filter(f.subfields, lambda s:
                s.code IN ('0', '1') AND s.value LIKE 'http%'),
            lambda s: {'tag': f.tag, 'code': s.code, 'uri': s.value})));

-- All $0/$1 values (URI-shaped or not), for the source-specific filters below.
CREATE OR REPLACE MACRO marc_sf01(fields) AS
    list_transform(
        list_filter(
            flatten(list_transform(
                list_filter(fields, lambda f: f.subfields IS NOT NULL),
                lambda f: f.subfields)),
            lambda s: s.code IN ('0', '1')),
        lambda s: s.value);

-- Library of Congress identifiers (id.loc.gov URIs).
CREATE OR REPLACE MACRO marc_ids_lc(fields) AS
    list_filter(marc_sf01(fields), lambda v: v LIKE '%id.loc.gov%');

-- VIAF identifiers (viaf.org URIs).
CREATE OR REPLACE MACRO marc_ids_viaf(fields) AS
    list_filter(marc_sf01(fields), lambda v: v LIKE '%viaf.org%');

-- OCLC FAST identifiers: '(OCoLC)fst...'-prefixed $0s and FAST URIs.
CREATE OR REPLACE MACRO marc_ids_fast(fields) AS
    list_filter(marc_sf01(fields), lambda v:
        v LIKE '(OCoLC)fst%' OR v LIKE '%worldcat.org/fast%' OR v LIKE '%fast.oclc.org%');

-- ---------------------------------------------------------------------------
-- Serials holdings patterns: 853-855 captions paired with 863-865 values.
-- ---------------------------------------------------------------------------

-- Zip a caption field's $a-$f with a value field's $a-$f by code:
-- one {code, cap, val} per enumeration subfield of the value field.
CREATE OR REPLACE MACRO marc_86x_zip(cap_f, val_f) AS
    list_filter(
        list_transform(val_f.subfields, lambda s: {
            'code': s.code,
            'cap': list_filter(cap_f.subfields, lambda c: c.code = s.code)[1].value,
            'val': s.value}),
        lambda p: p.code BETWEEN 'a' AND 'f');

-- Pair each 863/864/865 with its 853/854/855 caption on the $8 link (the part
-- of the value field's $8 before '.', since 863 $8 carries link.sequence).
-- caption_field is NULL when no caption with a matching $8 exists.
CREATE OR REPLACE MACRO marc_holdings_pairs(fields) AS
    list_transform(
        list_filter(fields, lambda f:
            f.tag IN ('863', '864', '865') AND f.subfields IS NOT NULL),
        lambda v: {
            'link': split_part(
                list_filter(v.subfields, lambda s: s.code = '8')[1].value, '.', 1),
            'caption_field': list_filter(fields, lambda c:
                c.tag = CASE v.tag WHEN '863' THEN '853'
                                   WHEN '864' THEN '854'
                                   ELSE '855' END
                AND c.subfields IS NOT NULL
                AND list_filter(c.subfields, lambda s2: s2.code = '8')[1].value =
                    split_part(list_filter(v.subfields, lambda s3: s3.code = '8')[1].value,
                               '.', 1))[1],
            'value_field': v});

-- Human-readable enumeration/chronology, e.g. "v.3:no.2(1998:Mar.)":
-- caption+value pairs whose caption is not parenthesized join as
-- caption||value on ':'; parenthesized captions (chronology, e.g. "(year)")
-- contribute just their values, joined on ':' inside one trailing "(...)".
-- Simplification (documented): plain caption:value joins over $a-$f, no
-- chronology arithmetic or compressed-holdings expansion.
CREATE OR REPLACE MACRO marc_expand_863(cap_f, val_f) AS
    coalesce(list_aggregate(
        list_transform(
            list_filter(marc_86x_zip(cap_f, val_f),
                        lambda p: p.cap IS NULL OR p.cap NOT LIKE '(%'),
            lambda p: coalesce(p.cap, '') || p.val),
        'string_agg', ':'), '') ||
    CASE WHEN len(list_filter(marc_86x_zip(cap_f, val_f),
                              lambda p: p.cap LIKE '(%')) > 0
         THEN '(' || list_aggregate(
                  list_transform(
                      list_filter(marc_86x_zip(cap_f, val_f),
                                  lambda p: p.cap LIKE '(%'),
                      lambda p: p.val),
                  'string_agg', ':') || ')'
         ELSE '' END;

-- ---------------------------------------------------------------------------
-- Validation rulepacks: MARC 21 bibliographic / authority / holdings Avram
-- schemas (schemas/*.avram.json) embedded as constants.
-- ---------------------------------------------------------------------------
-- BEGIN GENERATED rulepack macros (tools/gen_schema_macros.py; edit schemas/*.json, not this block)
-- marc_validate_bib: schemas/marc21_bibliographic.avram.json embedded as a constant so the
-- Avram schema is parsed once at bind time.
