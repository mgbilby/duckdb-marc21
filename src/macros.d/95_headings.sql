CREATE OR REPLACE MACRO marc_authority_refs(leader, fields) AS
    CASE WHEN marc_format(leader) = 'authority' THEN
        list_transform(
            list_filter(fields, lambda f:
                f.subfields IS NOT NULL AND substr(f.tag, 1, 1) IN ('1', '4', '5')),
            lambda f: struct_pack(
                kind := CASE substr(f.tag, 1, 1)
                            WHEN '1' THEN 'authorized'
                            WHEN '4' THEN 'see_from'
                            ELSE 'see_also' END,
                tag := f.tag,
                heading := marc_heading_join(f)))
    ELSE [] END;

-- Flip candidates: bib headings (LIST(VARCHAR)) that NACO-match a see_from
-- tracing in one authority record's refs, each paired with that record's
-- authorized (1XX) heading.  see_also tracings never flip.
CREATE OR REPLACE MACRO marc_heading_flips(bib_headings, auth_refs) AS
    list_transform(
        list_filter(bib_headings, lambda h:
            len(list_filter(auth_refs, lambda r:
                r.kind = 'see_from' AND marc_naco(r.heading) = marc_naco(h))) > 0),
        lambda h: struct_pack(
            heading := h,
            authorized := list_filter(auth_refs, lambda r: r.kind = 'authorized')[1].heading));

-- ---------------------------------------------------------------------------
-- Bib heading extraction, for heading-change impact analysis (the workflow —
-- old/new authority snapshot diff joined against these — is a recipe in
-- docs/RECIPES.md, not a macro).  Covered tags: main entries 100/110/111/130,
-- every 6XX, added entries 700/710/711/730/740; 76X-78X linking entries and
-- 8XX series are deliberately out of scope.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_headings(fields) AS
    list_transform(
        list_filter(fields, lambda f:
            f.subfields IS NOT NULL AND
            (f.tag LIKE '6%' OR
             f.tag IN ('100', '110', '111', '130', '700', '710', '711', '730', '740'))),
        lambda f: marc_heading_join(f));

CREATE OR REPLACE MACRO marc_headings_naco(fields) AS
    list_transform(marc_headings(fields), lambda h: marc_naco(h));

-- ---------------------------------------------------------------------------
-- 856 URL extraction for link auditing: one entry per 856 that carries a $u.
-- uri is the field's first $u, link_text prefers $y (link text) over $z
-- (public note), materials is $3.  Pair with the community http_client
-- extension to check the links (docs/RECIPES.md; not a dependency here).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_urls_856(fields) AS
    list_transform(
        list_filter(fields, lambda f:
            f.tag = '856' AND f.subfields IS NOT NULL AND
            len(list_filter(f.subfields, lambda s: s.code = 'u')) > 0),
        lambda f: struct_pack(
            uri := list_filter(f.subfields, lambda s: s.code = 'u')[1].value,
            link_text := coalesce(
                list_filter(f.subfields, lambda s: s.code = 'y')[1].value,
                list_filter(f.subfields, lambda s: s.code = 'z')[1].value),
            materials := list_filter(f.subfields, lambda s: s.code = '3')[1].value));

-- ---------------------------------------------------------------------------
-- Fuzzy deduplication.  marc_dedupe_key is marc_matchkey under its workflow
-- name (NACO-normalized 245 $a $b first-40 || normalized ISBN || year);
-- marc_dedupe_candidates scores every unordered record pair of a file (or
-- glob) by jaro_winkler_similarity over NACO-normalized 245 $a titles, and
-- keeps pairs at or above the threshold — plus every exact match-key pair
-- regardless of threshold.  Records without a 245 $a score NULL and appear
-- only via the match-key rule.  Quadratic in file size by design: block first
-- (e.g. by marc_dedupe_key or year) for large files — see docs/RECIPES.md.
-- ---------------------------------------------------------------------------
