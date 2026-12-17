/*
  10  Controls: data quality exceptions and the migration reconciliation

  dq.dq_exceptions            every record or party a data steward should look at
  recon.recon_control_totals  legacy customer system vs Customer Master, side by side (sign-off numbers)
  recon.recon_exceptions      every difference that has to be explained or fixed before cutover

  Tax IDs are masked (XXX-XX-1234) because people read these tables.
  The reconciliation always compares BOTH systems, whichever one the cutover switch uses.
*/
USE PartyFeed;
GO

DROP TABLE IF EXISTS dq.dq_exceptions;
CREATE TABLE dq.dq_exceptions (
    source_system       nvarchar(50)   NULL,
    _source_file        nvarchar(260)  NULL,
    source_customer_id  nvarchar(400)  NULL,
    account_number      nvarchar(400)  NULL,
    party_id            nvarchar(460)  NULL,
    check_name          varchar(40)    NOT NULL,
    severity            varchar(10)    NOT NULL CHECK (severity IN ('HIGH', 'MEDIUM', 'LOW')),
    detail              nvarchar(1000) NULL
);

DROP TABLE IF EXISTS recon.recon_control_totals;
CREATE TABLE recon.recon_control_totals (
    sort_order    int           NOT NULL,
    metric        nvarchar(200) NOT NULL,
    legacy_value  int           NULL,
    new_value     int           NULL,
    difference    int           NULL,
    note          nvarchar(200) NULL
);

DROP TABLE IF EXISTS recon.recon_exceptions;
CREATE TABLE recon.recon_exceptions (
    check_name      varchar(40)    NOT NULL,
    severity        varchar(10)    NOT NULL CHECK (severity IN ('HIGH', 'MEDIUM', 'LOW')),
    legacy_id       nvarchar(400)  NULL,
    customer_id     nvarchar(400)  NULL,
    account_number  nvarchar(400)  NULL,
    detail          nvarchar(1000) NULL
);
GO

CREATE OR ALTER PROCEDURE etl.usp_build_controls
AS
BEGIN
    SET NOCOUNT ON;

    --------------------------------------------------------------------------------------------
    -- Data quality exceptions
    --------------------------------------------------------------------------------------------
    TRUNCATE TABLE dq.dq_exceptions;

    DROP TABLE IF EXISTS #recs;
    SELECT * INTO #recs FROM intermediate.int_records_resolved;

    INSERT dq.dq_exceptions (source_system, _source_file, source_customer_id, account_number, party_id, check_name, severity, detail)
    -- No customer ID: no party key, so the account is left out of the feed
    SELECT source_system, _source_file, source_customer_id, account_number, party_id,
           'MISSING_SOURCE_ID', 'HIGH',
           N'No source customer ID: the record cannot get a party key, account left out of the feed'
    FROM #recs WHERE party_key_status = 'MISSING_SOURCE_ID'
    UNION ALL
    SELECT source_system, _source_file, source_customer_id, account_number, party_id,
           'MISSING_TAX_ID', 'MEDIUM',
           N'Tax ID is blank or not a number (source value: ' + COALESCE(N'"' + tax_id_raw + N'"', N'blank') + N')'
    FROM #recs WHERE tax_id IS NULL AND party_key_status = 'KEYED'
    UNION ALL
    SELECT source_system, _source_file, source_customer_id, account_number, party_id,
           'INVALID_TAX_ID', 'MEDIUM', CONCAT(N'Tax ID has ', LEN(tax_id), N' digits, expected 9')
    FROM #recs WHERE LEN(tax_id) <> 9
    UNION ALL
    SELECT source_system, _source_file, source_customer_id, account_number, party_id,
           'BAD_MODIFIED_DATE', 'MEDIUM', CONCAT(N'Could not read modified date "', modified_date_raw, N'"')
    FROM #recs WHERE modified_date IS NULL
    -- A code the mapping does not translate (for example a new loan status)
    UNION ALL
    SELECT r.source_system, r._source_file, r.source_customer_id, r.account_number, r.party_id,
           'UNMAPPED_VALUE', 'MEDIUM',
           v.column_name + N': source value "' + v.raw_value + N'" is not in the value map'
    FROM #recs r
    CROSS APPLY (VALUES (N'party_type',        r.party_type_raw,        r.party_type),
                        (N'customer_status',   r.customer_status_raw,   r.customer_status),
                        (N'account_status',    r.account_status_raw,    r.account_status),
                        (N'relationship_role', r.relationship_role_raw, r.relationship_role)
                ) v (column_name, raw_value, std_value)
    WHERE v.raw_value IS NOT NULL AND v.std_value IS NULL;

    -- One party key, different tax IDs on its records: the source system has a data error
    WITH distinct_tax AS (
        SELECT DISTINCT party_id, tax_id FROM #recs WHERE party_id IS NOT NULL AND tax_id IS NOT NULL
    )
    INSERT dq.dq_exceptions (source_system, _source_file, source_customer_id, account_number, party_id, check_name, severity, detail)
    SELECT MAX(r.source_system), NULL, MAX(r.source_customer_id), NULL, r.party_id, 'TAX_ID_CONFLICT', 'HIGH',
           N'Records of this party carry different tax IDs: '
           + (SELECT STRING_AGG(etl.fn_mask_tax_id(d.tax_id), N', ') FROM distinct_tax d WHERE d.party_id = r.party_id)
    FROM #recs r
    WHERE r.party_id IS NOT NULL AND r.tax_id IS NOT NULL
    GROUP BY r.party_id
    HAVING COUNT(DISTINCT r.tax_id) > 1;

    --------------------------------------------------------------------------------------------
    -- Reconciliation: snapshots of both systems
    --------------------------------------------------------------------------------------------
    DROP TABLE IF EXISTS #legacy, #legacy_rel, #xref, #cm_all, #cm, #cm_rel;
    SELECT * INTO #legacy     FROM stg.stg_legacy_customer;
    SELECT * INTO #legacy_rel FROM stg.stg_legacy_account_rel;
    SELECT * INTO #xref       FROM stg.stg_cm_xref;
    SELECT * INTO #cm_rel     FROM intermediate.int_cm_relationship_current;

    -- every client ever seen: first origin (full load or CDC), deleted or not, number of versions
    SELECT customer_id,
           MIN(change_ts)                                                         AS first_seen,
           MAX(CASE WHEN is_current_version = 1 AND is_deleted = 1 THEN 1 ELSE 0 END) AS is_deleted,
           MAX(CASE WHEN version_no = 1 THEN record_origin END)                   AS first_origin,
           MAX(version_no)                                                        AS versions
    INTO #cm_all
    FROM intermediate.int_cm_client_history
    GROUP BY customer_id;

    SELECT c.*, a.address_line_1, a.city, a.effective_from AS address_from, h.versions
    INTO #cm
    FROM intermediate.int_cm_client_current c
    LEFT JOIN intermediate.int_cm_address_current a ON a.customer_id = c.customer_id
    LEFT JOIN #cm_all h ON h.customer_id = c.customer_id;

    -- Control totals --------------------------------------------------------------------------
    TRUNCATE TABLE recon.recon_control_totals;

    INSERT recon.recon_control_totals (sort_order, metric, legacy_value, new_value, note)
    SELECT 1, N'Customers', (SELECT COUNT(*) FROM #legacy), (SELECT COUNT(*) FROM #cm), N'Current, not deleted'
    UNION ALL
    SELECT 2, N'Active customers',
           (SELECT COUNT(*) FROM #legacy WHERE customer_status = N'ACTIVE'),
           (SELECT COUNT(*) FROM #cm WHERE customer_status = N'ACTIVE'), N''
    UNION ALL
    SELECT 3, N'Distinct tax IDs (people and businesses screened)',
           (SELECT COUNT(DISTINCT tax_id) FROM #legacy),
           (SELECT COUNT(DISTINCT tax_id) FROM #cm), N''
    UNION ALL
    SELECT 4, N'Tax IDs on more than one customer record (screened more than once)',
           (SELECT COUNT(*) FROM (SELECT tax_id FROM #legacy WHERE tax_id IS NOT NULL GROUP BY tax_id HAVING COUNT(*) > 1) d),
           (SELECT COUNT(*) FROM (SELECT tax_id FROM #cm WHERE tax_id IS NOT NULL GROUP BY tax_id HAVING COUNT(*) > 1) d),
           N'Duplicates in legacy are fixed by MERGED crosswalk links'
    UNION ALL
    SELECT 5, N'Deposit accounts',
           (SELECT COUNT(DISTINCT account_number) FROM #legacy_rel),
           (SELECT COUNT(DISTINCT account_number) FROM #cm_rel), N''
    UNION ALL
    SELECT 6, N'Active deposit accounts',
           (SELECT COUNT(DISTINCT account_number) FROM #legacy_rel WHERE account_status = N'ACTIVE'),
           (SELECT COUNT(DISTINCT account_number) FROM #cm_rel WHERE account_status = N'ACTIVE'), N''
    UNION ALL
    SELECT 7, N'Customer-to-account links', (SELECT COUNT(*) FROM #legacy_rel), (SELECT COUNT(*) FROM #cm_rel),
           N'Current relationships only'
    UNION ALL
    SELECT 10 + ROW_NUMBER() OVER (ORDER BY link_type), N'Crosswalk links: ' + link_type,
           COUNT(DISTINCT legacy_id), COUNT(DISTINCT customer_id),
           N'legacy IDs / Customer IDs in this kind of link'
    FROM #xref GROUP BY link_type;

    UPDATE recon.recon_control_totals SET difference = new_value - legacy_value;

    -- Exceptions ------------------------------------------------------------------------------
    -- HIGH    must be fixed before cutover (a customer or account would be lost or linked wrongly)
    -- MEDIUM  a real difference to confirm with the Customer Master team
    -- LOW     expected and explained (merges, splits, newer data in the Customer Master)
    TRUNCATE TABLE recon.recon_exceptions;

    -- linked pairs that should carry the same attributes
    DROP TABLE IF EXISTS #pairs;
    SELECT x.link_type, l.legacy_id, l.full_name AS l_name, l.address_line_1 AS l_address, l.tax_id AS l_tax_id,
           l.customer_status AS l_status, l.customer_status_raw AS l_status_raw, l.modified_date AS l_modified,
           c.customer_id, c.full_name AS c_name, c.address_line_1 AS c_address, c.tax_id AS c_tax_id,
           c.customer_status AS c_status, c.address_from, c.versions
    INTO #pairs
    FROM #xref x
    JOIN #legacy l ON l.legacy_id = x.legacy_id
    JOIN #cm c     ON c.customer_id = x.customer_id
    WHERE x.link_type IN (N'EXISTING', N'MERGED');

    INSERT recon.recon_exceptions (check_name, severity, legacy_id, customer_id, account_number, detail)
    -- 1. Legacy customers that never made it into the crosswalk
    SELECT 'LEGACY_NOT_MIGRATED', 'HIGH', l.legacy_id, NULL, NULL,
           N'Legacy customer ' + l.full_name + N' has no crosswalk entry'
    FROM #legacy l
    WHERE NOT EXISTS (SELECT 1 FROM #xref x WHERE x.legacy_id = l.legacy_id)

    -- 2. Crosswalk rows pointing at a Customer ID the Customer Master does not have
    UNION ALL
    SELECT 'XREF_TARGET_MISSING', 'HIGH', x.legacy_id, x.customer_id, NULL,
           N'Crosswalk points to ' + x.customer_id + N', which is not in the Customer Master'
    FROM #xref x
    WHERE NOT EXISTS (SELECT 1 FROM #cm_all h WHERE h.customer_id = x.customer_id)

    -- 3. Customers from the full load with no crosswalk row (customers created later by CDC are fine)
    UNION ALL
    SELECT 'CUSTOMER_NOT_LINKED', 'HIGH', NULL, c.customer_id, NULL,
           N'Customer ' + c.full_name + N' came in the full load but has no crosswalk entry'
    FROM #cm c
    JOIN #cm_all h ON h.customer_id = c.customer_id
    WHERE h.first_origin = 'FULL'
      AND NOT EXISTS (SELECT 1 FROM #xref x WHERE x.customer_id = c.customer_id)

    -- 4. Attribute differences for customers linked one-to-one or merged
    UNION ALL
    SELECT 'TAX_ID_MISMATCH', 'HIGH', legacy_id, customer_id, NULL,
           N'Tax ID ' + etl.fn_mask_tax_id(l_tax_id) + N' in legacy, ' + etl.fn_mask_tax_id(c_tax_id) + N' in Customer Master'
    FROM #pairs WHERE l_tax_id IS DISTINCT FROM c_tax_id

    UNION ALL
    SELECT 'NAME_MISMATCH',
           CASE WHEN link_type = N'MERGED' OR versions > 1 THEN 'LOW' ELSE 'MEDIUM' END,
           legacy_id, customer_id, NULL,
           N'Name "' + l_name + N'" in legacy, "' + c_name + N'" in Customer Master'
           + CASE WHEN link_type = N'MERGED' THEN N' (duplicate legacy record, merged)'
                  WHEN versions > 1 THEN N' (changed by CDC after the full load)' ELSE N'' END
    FROM #pairs WHERE l_name IS DISTINCT FROM c_name

    UNION ALL
    SELECT 'ADDRESS_MISMATCH',
           CASE WHEN address_from > CAST(l_modified AS date) OR link_type = N'MERGED' THEN 'LOW' ELSE 'MEDIUM' END,
           legacy_id, customer_id, NULL,
           N'Address "' + COALESCE(l_address, N'') + N'" in legacy, "' + COALESCE(c_address, N'') + N'" in Customer Master'
           + CASE WHEN address_from > CAST(l_modified AS date)
                  THEN N' (Customer Master address is newer, effective ' + CONVERT(nvarchar(10), address_from, 23) + N')'
                  WHEN link_type = N'MERGED' THEN N' (duplicate legacy record, merged)' ELSE N'' END
    FROM #pairs WHERE l_address IS DISTINCT FROM c_address

    UNION ALL
    SELECT 'STATUS_MISMATCH', CASE WHEN versions > 1 THEN 'LOW' ELSE 'MEDIUM' END,
           legacy_id, customer_id, NULL,
           N'Status ' + COALESCE(l_status, N'?') + N' (legacy code ' + COALESCE(l_status_raw, N'?')
           + N') vs ' + COALESCE(c_status, N'?') + N' in Customer Master'
           + CASE WHEN versions > 1 THEN N' (changed by CDC after the full load)' ELSE N'' END
    FROM #pairs WHERE l_status IS DISTINCT FROM c_status

    -- 5. Accounts in the legacy system with no relationship at all in the Customer Master
    UNION ALL
    SELECT 'ACCOUNT_NOT_MIGRATED', 'HIGH', r.legacy_id, NULL, r.account_number,
           N'Account ' + r.account_number + N' (' + r.product_description + N') has no Customer Master relationship'
    FROM #legacy_rel r
    WHERE NOT EXISTS (SELECT 1 FROM stg.stg_cm_relationship n WHERE n.account_number = r.account_number)

    -- 6. Account linked to a customer that does not come from any of its legacy owners
    UNION ALL
    SELECT 'ACCOUNT_OWNER_MISMATCH', 'HIGH', NULL, n.customer_id, n.account_number,
           N'Account ' + n.account_number + N' is linked to ' + n.customer_id + N' as ' + n.relationship_role
           + N', but its legacy owners map to '
           + COALESCE((SELECT STRING_AGG(m.customer_id, N', ')
                       FROM (SELECT DISTINCT x.customer_id
                             FROM #legacy_rel r JOIN #xref x ON x.legacy_id = r.legacy_id
                             WHERE r.account_number = n.account_number) m), N'nobody')
    FROM #cm_rel n
    WHERE EXISTS (SELECT 1 FROM #legacy_rel la WHERE la.account_number = n.account_number)
      AND NOT EXISTS (SELECT 1 FROM #legacy_rel r JOIN #xref x ON x.legacy_id = r.legacy_id
                      WHERE r.account_number = n.account_number AND x.customer_id = n.customer_id)

    -- 7. Expected changes, listed so a reviewer can sign them off
    UNION ALL
    SELECT 'MERGE', 'LOW', STRING_AGG(legacy_id, N', ') WITHIN GROUP (ORDER BY legacy_id), customer_id, NULL,
           N'Legacy records ' + STRING_AGG(legacy_id, N', ') WITHIN GROUP (ORDER BY legacy_id) + N' merged into ' + customer_id
    FROM #xref WHERE link_type = N'MERGED' GROUP BY customer_id

    UNION ALL
    SELECT 'SPLIT', 'LOW', legacy_id, STRING_AGG(customer_id, N', ') WITHIN GROUP (ORDER BY customer_id), NULL,
           N'Legacy record ' + legacy_id + N' split into ' + STRING_AGG(customer_id, N', ') WITHIN GROUP (ORDER BY customer_id)
    FROM #xref WHERE link_type = N'SPLIT' GROUP BY legacy_id

    UNION ALL
    SELECT 'NEW_IN_CUSTOMER_MASTER', 'LOW', NULL, h.customer_id, NULL,
           N'Created in the Customer Master '
           + CASE WHEN h.first_origin = 'CDC' THEN N'after the full load (CDC)' ELSE N'with no legacy record (crosswalk NEW)' END
           + CASE WHEN h.is_deleted = 1 THEN N', later deleted' ELSE N'' END
    FROM #cm_all h
    WHERE h.first_origin = 'CDC'
       OR EXISTS (SELECT 1 FROM #xref x WHERE x.customer_id = h.customer_id AND x.link_type = N'NEW');
END;
GO
