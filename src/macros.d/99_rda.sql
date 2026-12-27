CREATE OR REPLACE MACRO marc_rda_check(leader, fields) AS
    CASE WHEN marc_format(leader) = 'bibliographic' THEN
        list_filter([
            CASE WHEN marc_leader_pos(leader, 18) = 'a' THEN 'desc_aacr2' END,
            CASE WHEN NOT list_contains(marc_subfields(fields, '040', 'e'), 'rda')
                 THEN 'no_040e_rda' END,
            CASE WHEN len(marc_fields(fields, '336')) = 0 THEN 'missing_336' END,
            CASE WHEN len(marc_fields(fields, '337')) = 0 THEN 'missing_337' END,
            CASE WHEN len(marc_fields(fields, '338')) = 0 THEN 'missing_338' END,
            CASE WHEN marc_subfield(fields, '245', 'h') IS NOT NULL THEN 'gmd_245h' END,
            CASE WHEN len(marc_fields(fields, '260')) > 0 AND len(marc_fields(fields, '264')) = 0
                 THEN 'only_260' END,
            CASE WHEN marc_rda_expand(fields) <> fields THEN 'aacr2_abbreviations' END,
            CASE WHEN len(list_filter(marc_subfields(fields, '260', 'a'),
                                      lambda v: v ILIKE '%[s.l.%')) > 0
                   OR len(list_filter(marc_subfields(fields, '260', 'b'),
                                      lambda v: v ILIKE '%[s.n.%')) > 0
                 THEN 'sl_sn_260' END,
            CASE WHEN coalesce(marc_subfield(fields, '245', 'c'), '') ILIKE '%et al%'
                 THEN 'et_al_245' END,
            CASE WHEN len(list_filter(fields, lambda f:
                        f.tag IN ('100', '110', '111') AND (f.subfields IS NULL OR
                        len(list_filter(f.subfields, lambda s: s.code IN ('e', '4'))) = 0))) > 0
                 THEN 'no_relator_1xx' END,
            CASE WHEN len(list_filter(fields, lambda f:
                        f.tag IN ('700', '710', '711') AND (f.subfields IS NULL OR
                        len(list_filter(f.subfields, lambda s: s.code IN ('e', '4'))) = 0))) > 0
                 THEN 'no_relator_7xx' END
        ], lambda x: x IS NOT NULL)
    ELSE [] END;
