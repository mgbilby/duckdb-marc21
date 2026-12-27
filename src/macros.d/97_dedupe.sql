CREATE OR REPLACE MACRO marc_dedupe_key(fields) AS marc_matchkey(fields);

CREATE OR REPLACE MACRO marc_dedupe_candidates(path, threshold) AS TABLE
WITH recs AS (
    SELECT file, record_no,
           marc_subfield(fields, '245', 'a') AS title,
           marc_matchkey(fields)             AS matchkey
    FROM read_marc(path)),
pairs AS (
    SELECT a.file      AS file_a,
           a.record_no AS record_no_a,
           b.file      AS file_b,
           b.record_no AS record_no_b,
           a.title     AS title_a,
           b.title     AS title_b,
           jaro_winkler_similarity(marc_naco(a.title), marc_naco(b.title)) AS similarity,
           a.matchkey IS NOT NULL AND a.matchkey = b.matchkey              AS same_matchkey
    FROM recs a
    JOIN recs b ON a.file < b.file OR (a.file = b.file AND a.record_no < b.record_no))
SELECT * FROM pairs
WHERE similarity >= threshold OR same_matchkey
ORDER BY file_a, record_no_a, file_b, record_no_b;

-- ---------------------------------------------------------------------------
-- RDA readiness check for AACR2-era bibliographic records: the fields most
-- commonly overlooked (or left in AACR2 form) when records predate RDA.
-- Returns a list of issue codes, empty when nothing was flagged; non-
-- bibliographic leaders yield an empty list.
--   desc_aacr2           Leader/18 = 'a' (record still coded AACR2)
--   no_040e_rda          no 040 $e 'rda' cataloging-convention marker
--   missing_336/337/338  RDA content/media/carrier types absent
--                        (marc_generate_33x derives them from the leader)
--   gmd_245h             245 $h GMD, deprecated in RDA in favor of 33X
--   only_260             publication in 260 with no 264 (RDA prefers 264)
--   aacr2_abbreviations  250/300 abbreviations that marc_rda_expand would
--                        spell out (p., v., ill., ed., ...)
--   sl_sn_260            [S.l.] / [s.n.] in 260, replaced in RDA by
--                        '[Place of publication not identified]' etc.
--   et_al_245            '[et al.]' in the 245 $c statement of responsibility
--   no_relator_1xx/7xx   100/110/111 (or 700/710/711) name entries with
--                        neither a $e relationship designator nor a $4 code
-- ---------------------------------------------------------------------------
