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
