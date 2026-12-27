CREATE OR REPLACE MACRO marc_add_local(fields, tag_, i1, i2, codes_list, values_list) AS
    marc_add_field(fields, struct_pack(
        tag := tag_, ind1 := i1, ind2 := i2, value := NULL::VARCHAR,
        subfields := list_transform(range(1, len(codes_list) + 1),
            lambda i: struct_pack(code := codes_list[i], value := values_list[i]))));

-- Provenance stamp: 949 __ $a org_code $d <load date>.  The date is today
-- rendered as YYYY-MM-DD (now() cast down to DATE, which stays in core —
-- current_date/today() live in icu); 949 and $d are conventional local
-- choices (change the template with marc_add_local for site practice).
CREATE OR REPLACE MACRO marc_stamp(fields, org_code) AS
    marc_add_local(fields, '949', ' ', ' ',
                   ['a', 'd'], [org_code, now()::TIMESTAMP::DATE::VARCHAR]);

-- ---------------------------------------------------------------------------
-- Authority cross-references.  Headings are a field's alphabetic subfield
-- values joined with ' '; the tracing-control subfield $w and all numeric
-- control subfields ($0-$9) are excluded, so 400 $w nne $a X reads as "X".
-- Cross-record work (matching a bib file against an authority file) is a SQL
-- join written by the caller — see docs/RECIPES.md.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_heading_join(f) AS
    list_aggregate(
        list_transform(
            list_filter(f.subfields, lambda s: s.code BETWEEN 'a' AND 'z' AND s.code != 'w'),
            lambda s: s.value),
        'string_agg', ' ');

-- One entry per 1XX/4XX/5XX field of an authority record:
--   kind 'authorized' (1XX), 'see_from' (4XX), 'see_also' (5XX).
-- Non-authority leaders yield an empty list — bibliographic 4XX/5XX are
-- series statements and notes, not tracings.
