"""
Generate fake source files into landing/ (plays the role of the shared drop folder).

Customer platform (being migrated from a legacy customer system to a new Customer Master):
  LEGACY_CUSTOMER_20261213.xlsx, LEGACY_ACCOUNT_REL_20261213.xlsx    final legacy extract
  CM_CLIENT_20261214.xlsx + CM_CLIENT_CDC_20261215/16.xlsx           new platform, full load + CDC
  CM_ADDRESS_20261214.xlsx, CM_RELATIONSHIP_20261214.xlsx, CM_XREF_20261214.xlsx

Product systems (each sends one flat file with its own column names and its own customer ID):
  CARDS_20261215.xlsx, LOANS_20261215.xlsx
  WEALTH_20261215.xlsx   a NEW source with no mapping yet (used to demo suggest_mapping.py)

ALL DATA IS FAKE. Every SSN and tax ID starts with 000, which is never issued.

Run:  python data/generate_sources.py
"""
import random
from datetime import datetime, timedelta
from pathlib import Path

import pandas as pd
from faker import Faker

SEED = 42
ROOT = Path(__file__).resolve().parents[1]
LANDING = ROOT / "landing"

rng = random.Random(SEED)
fake = Faker("en_US")
Faker.seed(SEED)


# ---------------------------------------------------------------------------
# 1. The "real world": one list of people and businesses that all sources share
# ---------------------------------------------------------------------------
def make_parties():
    parties = []
    used_tax_ids = set()

    def new_tax_id():
        while True:
            digits = "000" + "".join(str(rng.randint(0, 9)) for _ in range(6))
            if digits not in used_tax_ids:
                used_tax_ids.add(digits)
                return digits

    for i in range(70):
        state = "NJ" if i < 15 else fake.state_abbr(include_territories=False, include_freely_associated_states=False)
        zip_code = "07" + str(rng.randint(0, 999)).zfill(3) if state == "NJ" else fake.zipcode_in_state(state)
        parties.append({
            "idx": i,
            "legacy_id": "L" + str(100001 + i),
            "party_type": "INDIVIDUAL",
            "first": fake.first_name(),
            "last": fake.last_name(),
            "address": fake.street_address(),
            "city": fake.city(),
            "state": state,
            "zip": zip_code,
            "tax_id": new_tax_id(),
        })
    for b in range(6):
        parties.append({
            "idx": 100 + b,
            "legacy_id": "L" + str(200001 + b),
            "party_type": "BUSINESS",
            "first": "",
            "last": fake.company().upper(),
            "address": fake.street_address(),
            "city": fake.city(),
            "state": "NY",
            "zip": fake.zipcode_in_state("NY"),
            "tax_id": new_tax_id(),
        })
    return parties


def full_name(p):
    return p["last"] if p["party_type"] == "BUSINESS" else p["first"] + " " + p["last"]


def ssn_dashed(tax_id):
    return tax_id[:3] + "-" + tax_id[3:5] + "-" + tax_id[5:]


def ein_dashed(tax_id):
    return tax_id[:2] + "-" + tax_id[2:]


def rand_date(start="2026-01-01", end="2026-12-10"):
    s = datetime.fromisoformat(start)
    e = datetime.fromisoformat(end)
    return s + timedelta(seconds=rng.randint(0, int((e - s).total_seconds())))


def acct_no(prefix_digit, n=10):
    return str(prefix_digit) + "".join(str(rng.randint(0, 9)) for _ in range(n - 1))


PARTIES = make_parties()
BY_IDX = {p["idx"]: p for p in PARTIES}
individuals = [p for p in PARTIES if p["party_type"] == "INDIVIDUAL"]
businesses = [p for p in PARTIES if p["party_type"] == "BUSINESS"]


# ---------------------------------------------------------------------------
# 2. CUSTOMER PLATFORM: the legacy customer system is being replaced by a new Customer Master.
#    Deposit accounts are held on the customer platform, so both systems also send
#    customer-to-account relationships.
#
#    Legacy system (frozen final extract, flat files, cryptic headers)
#      LEGACY_CUSTOMER_20261213.xlsx      one row per legacy customer, key LGCY_ID
#      LEGACY_ACCOUNT_REL_20261213.xlsx   one row per legacy customer per account
#
#    Customer Master (new platform, one feed per entity)
#      CM_CLIENT_20261214.xlsx            full load of clients, key CUSTOMER_ID
#      CM_CLIENT_CDC_20261215/16.xlsx     change data capture: I / U / D after-images
#      CM_ADDRESS_20261214.xlsx           addresses with type and effective dates
#      CM_RELATIONSHIP_20261214.xlsx      customer-to-account roles with effective dates
#      CM_XREF_20261214.xlsx              crosswalk LEGACY_ID -> CUSTOMER_ID
#                                         (EXISTING, MERGED, SPLIT, NEW)
# ---------------------------------------------------------------------------
DEPOSIT_PRODUCTS = [
    ("DDA", "DDA-STD", "STANDARD CHECKING"),
    ("DDA", "DDA-PRM", "PREMIUM CHECKING"),
    ("SAV", "SAV-HY", "HIGH YIELD SAVINGS"),
    ("CD", "CD-12M", "12 MONTH CERTIFICATE OF DEPOSIT"),
]
BUSINESS_DEPOSIT = ("DDA", "DDA-BUS", "BUSINESS CHECKING")
LEGACY_REL_CD = {"OWNER": "O", "JOINT_OWNER": "J", "POA": "P", "TRUSTEE": "T", "BENEFICIARY": "B"}

FULL_LOAD_TS = datetime(2026, 12, 14, 6, 0)
AS_OF = datetime(2026, 12, 16)


def new_person(i, tax_ids):
    """Someone who only exists in the new Customer Master (opened after the legacy freeze)."""
    while True:
        t = "000" + "".join(str(rng.randint(0, 9)) for _ in range(6))
        if t not in tax_ids:
            tax_ids.add(t)
            break
    st = fake.state_abbr(include_territories=False, include_freely_associated_states=False)
    return {"idx": 900 + i, "legacy_id": None, "party_type": "INDIVIDUAL", "first": fake.first_name(),
            "last": fake.last_name(), "address": fake.street_address(), "city": fake.city(), "state": st,
            "zip": fake.zipcode_in_state(st), "tax_id": t}


def build_platform():
    platform = individuals[0:50] + businesses[0:4]
    tax_ids = {p["tax_id"] for p in PARTIES}
    newcomers = [new_person(i, tax_ids) for i in range(3)]
    cust_id = {p["idx"]: "CUST" + str(5000000 + n) for n, p in enumerate(platform + newcomers)}

    # ---- The true accounts and who is related to them ------------------------------------
    accounts = []

    def add_account(owners, prod=None, status="OPEN"):
        prod = prod or rng.choice(DEPOSIT_PRODUCTS)
        acct = {"acct": acct_no(1), "prod": prod, "open": rand_date("2016-01-01", "2025-12-31"),
                "updated": rand_date("2026-01-01", "2026-12-12"), "status": status, "rels": []}
        for p, role in owners:
            acct["rels"].append({"p": p, "role": role, "eff_from": acct["open"], "eff_to": None})
        accounts.append(acct)
        return acct

    for p in platform:
        if p["party_type"] == "BUSINESS":
            add_account([(p, "OWNER")], BUSINESS_DEPOSIT)
        else:
            for prod in rng.sample(DEPOSIT_PRODUCTS, rng.choice([1, 1, 2])):
                add_account([(p, "OWNER")], prod, status=rng.choice(["OPEN"] * 12 + ["CLOSED"]))
    for i in range(0, 16, 2):                                    # joint accounts
        add_account([(individuals[i], "OWNER"), (individuals[i + 1], "JOINT_OWNER")], DEPOSIT_PRODUCTS[0])
    for k in range(3):                                           # power of attorney on someone else's account
        accounts[k]["rels"].append({"p": individuals[30 + k], "role": "POA",
                                    "eff_from": datetime(2024, 3, 1), "eff_to": None})
    for k in range(2):                                           # beneficiaries
        accounts[5 + k]["rels"].append({"p": individuals[35 + k], "role": "BENEFICIARY",
                                        "eff_from": datetime(2023, 6, 1), "eff_to": None})
    accounts[-1]["rels"][1]["eff_to"] = datetime(2026, 11, 30)  # joint owner removed last month
    for p in newcomers:
        add_account([(p, "OWNER")], DEPOSIT_PRODUCTS[2])

    # Merges: these three people had TWO legacy customer records each (duplicates).
    merged = individuals[40:43]
    dup_legacy_id = {p["idx"]: "L3" + str(10001 + k) for k, p in enumerate(merged)}
    dup_accounts = {p["idx"]: add_account([(p, "OWNER")], DEPOSIT_PRODUCTS[3]) for p in merged}

    # Splits: in legacy ONE record covered two people (the joint partner had no record of their own)
    split_pairs = [(individuals[10], individuals[11]), (individuals[12], individuals[13])]
    split_child = {b["idx"]: a for a, b in split_pairs}

    # Movers: new residential address from 2026-12-01 in Customer Master; legacy still has the old one
    movers = individuals[20:25]
    old_address = {}
    for p in movers:
        old_address[p["idx"]] = (p["address"], p["city"])
        p["address"] = fake.street_address()
        p["city"] = fake.city()

    missing_in_new = {individuals[48]["idx"], individuals[49]["idx"]}   # never made it to Customer Master
    unlinked = individuals[47]                                          # crosswalk points at a wrong ID

    # ---- Legacy customer and relationship files ------------------------------------------
    legacy_cust, legacy_rel = [], []

    def legacy_id_for(p, acct=None):
        if p["idx"] in split_child:
            return split_child[p["idx"]]["legacy_id"]
        if acct is not None and p["idx"] in dup_accounts and acct is dup_accounts[p["idx"]]:
            return dup_legacy_id[p["idx"]]
        return p["legacy_id"]

    for p in platform:
        if p["idx"] in split_child:
            continue  # no legacy record of their own
        addr, city = old_address.get(p["idx"], (p["address"], p["city"]))
        is_bus = p["party_type"] == "BUSINESS"
        legacy_cust.append({
            "LGCY_ID": p["legacy_id"],
            "CUST_NM": full_name(p).upper(),
            "CUST_TYP_CD": "B" if is_bus else "I",
            "ADDR_LN_1": addr.upper(),
            "CITY_NM": city.upper(),
            "ST_CD": p["state"],
            "ZIP_CD": p["zip"],
            "TAX_ID_NBR": ein_dashed(p["tax_id"]) if is_bus else ssn_dashed(p["tax_id"]),
            "CUST_STAT_CD": "A",
            "LST_UPDT_DT": rand_date("2025-06-01", "2026-12-12").strftime("%m/%d/%Y"),
        })
        if p["idx"] in dup_legacy_id:
            legacy_cust.append(dict(legacy_cust[-1], **{
                "LGCY_ID": dup_legacy_id[p["idx"]],
                "CUST_NM": (p["first"][0] + " " + p["last"]).upper(),
                "ADDR_LN_1": fake.street_address().upper(),
                "LST_UPDT_DT": rand_date("2019-01-01", "2022-12-31").strftime("%m/%d/%Y"),
            }))
    legacy_cust[3]["CUST_STAT_CD"] = "I"
    legacy_cust[6]["CUST_STAT_CD"] = "D"  # dormant: legacy-only code

    for a in accounts:
        for r in a["rels"]:
            p = r["p"]
            if p["idx"] >= 900 or (r["eff_to"] is not None):
                continue  # newcomers never existed in legacy; ended relationships are not extracted
            legacy_rel.append({
                "LGCY_ID": legacy_id_for(p, a),
                "ACCT_NBR": a["acct"],
                "PROD_CD": a["prod"][0],
                "SUB_PROD_CD": a["prod"][1],
                "PROD_DESC": a["prod"][2],
                "ACCT_STAT_CD": "A" if a["status"] == "OPEN" else "C",
                "REL_CD": LEGACY_REL_CD[r["role"]],
                "ACCT_OPEN_DT": a["open"].strftime("%m/%d/%Y"),
                "LST_UPDT_DT": a["updated"].strftime("%m/%d/%Y"),
            })

    # ---- Customer Master entity feeds ---------------------------------------------------
    cm_client, cm_address, cm_rel, cm_xref = [], [], [], []

    def client_row(p, status="ACTIVE", updated=None):
        is_bus = p["party_type"] == "BUSINESS"
        return {
            "CUSTOMER_ID": cust_id[p["idx"]],
            "PARTY_TYPE_CD": "O" if is_bus else "P",
            "FIRST_NM": "" if is_bus else p["first"],
            "MIDDLE_NM": "",
            "LAST_NM": "" if is_bus else p["last"],
            "ORG_NM": p["last"] if is_bus else "",
            "TAX_ID": p["tax_id"],
            "TAX_ID_TYPE_CD": "EIN" if is_bus else "SSN",
            "CLIENT_STATUS_CD": status,
            "SRC_UPDT_TS": updated or rand_date("2026-09-01", "2026-12-13"),
        }

    in_new = [p for p in platform if p["idx"] not in missing_in_new] + newcomers
    for p in in_new:
        cm_client.append(client_row(p))
    by_cust = {r["CUSTOMER_ID"]: r for r in cm_client}
    by_cust[cust_id[individuals[9]["idx"]]]["MIDDLE_NM"] = "R"                  # name differs from legacy
    t = by_cust[cust_id[individuals[8]["idx"]]]["TAX_ID"]                         # keying error in new system
    by_cust[cust_id[individuals[8]["idx"]]]["TAX_ID"] = t[:7] + t[8] + t[7]

    addr_seq = [0]

    def add_address(p, addr_type, line, city, eff_from, eff_to=None):
        addr_seq[0] += 1
        cm_address.append({
            "ADDRESS_ID": "A" + str(800000 + addr_seq[0]),
            "CUSTOMER_ID": cust_id[p["idx"]],
            "ADDR_TYPE_CD": addr_type,
            "ADDR_LINE_1": line,
            "CITY": city,
            "STATE_CD": p["state"],
            "POSTAL_CD": p["zip"],
            "EFF_FROM_DT": eff_from,
            "EFF_TO_DT": eff_to,
        })

    for n, p in enumerate(in_new):
        if p["idx"] == individuals[44]["idx"]:
            add_address(p, "MAIL", "PO BOX " + str(rng.randint(100, 9999)), p["city"], datetime(2020, 1, 1))
            continue  # only a mailing address on file
        if p["idx"] in old_address:
            line, city = old_address[p["idx"]]
            add_address(p, "RES", line, city, datetime(2018, 5, 1), datetime(2026, 11, 30))
            add_address(p, "RES", p["address"], p["city"], datetime(2026, 12, 1))
        else:
            add_address(p, "RES", p["address"], p["city"], rand_date("2015-01-01", "2025-12-31"))
        if n % 6 == 0:
            add_address(p, "MAIL", "PO BOX " + str(rng.randint(100, 9999)), p["city"], datetime(2021, 1, 1))

    rel_seq = [0]
    skip_acct = next(a for a in accounts if a["rels"][0]["p"] is individuals[7])       # not migrated
    wrong_acct = next(a for a in accounts if a["rels"][0]["p"] is individuals[5])      # linked to wrong customer
    for a in accounts:
        if a is skip_acct:
            continue
        for r in a["rels"]:
            p = r["p"]
            if p["idx"] in missing_in_new:
                continue
            owner = individuals[6] if (a is wrong_acct and r["role"] == "OWNER") else p
            rel_seq[0] += 1
            cm_rel.append({
                "REL_ID": "R" + str(600000 + rel_seq[0]),
                "CUSTOMER_ID": cust_id[owner["idx"]],
                "ACCOUNT_NO": a["acct"],
                "SRC_SYS_CD": "DEPOSITS",
                "PRODUCT_CD": a["prod"][0],
                "SUB_PRODUCT_CD": a["prod"][1],
                "PRODUCT_DESC": a["prod"][2],
                "ACCOUNT_STATUS_CD": a["status"],
                "ACCOUNT_OPEN_DT": a["open"],
                "REL_ROLE_CD": r["role"],
                "EFF_FROM_DT": r["eff_from"],
                "EFF_TO_DT": r["eff_to"],
                "SRC_UPDT_TS": a["updated"],
            })

    link_dt = datetime(2026, 11, 15)
    for p in platform:
        if p["idx"] in missing_in_new or p["idx"] in split_child:
            continue
        if p is unlinked:
            cm_xref.append({"LEGACY_ID": p["legacy_id"], "CUSTOMER_ID": "CUST5999998", "LINK_TYPE_CD": "EXISTING",
                            "LINK_EFF_DT": link_dt})
            continue
        children = [b for a, b in split_pairs if a is p]
        if children:
            for q in [p] + children:
                cm_xref.append({"LEGACY_ID": p["legacy_id"], "CUSTOMER_ID": cust_id[q["idx"]], "LINK_TYPE_CD": "SPLIT",
                                "LINK_EFF_DT": link_dt})
        elif p["idx"] in dup_legacy_id:
            for lid in (p["legacy_id"], dup_legacy_id[p["idx"]]):
                cm_xref.append({"LEGACY_ID": lid, "CUSTOMER_ID": cust_id[p["idx"]], "LINK_TYPE_CD": "MERGED",
                                "LINK_EFF_DT": link_dt})
        else:
            cm_xref.append({"LEGACY_ID": p["legacy_id"], "CUSTOMER_ID": cust_id[p["idx"]], "LINK_TYPE_CD": "EXISTING",
                            "LINK_EFF_DT": link_dt})
    for p in newcomers:
        cm_xref.append({"LEGACY_ID": "", "CUSTOMER_ID": cust_id[p["idx"]], "LINK_TYPE_CD": "NEW", "LINK_EFF_DT": link_dt})

    # ---- Change data capture after the full load -----------------------------------------
    extra = [new_person(10 + i, tax_ids) for i in range(2)]
    for p in extra:
        cust_id[p["idx"]] = "CUST" + str(5100000 + p["idx"])

    def cdc(op, ts, row):
        return dict({"OP_CD": op, "CHANGE_TS": ts}, **row)

    married = dict(by_cust[cust_id[individuals[1]["idx"]]])
    cdc_d1 = [
        cdc("U", datetime(2026, 12, 15, 9, 12), dict(married, LAST_NM=fake.last_name(), SRC_UPDT_TS=datetime(2026, 12, 15, 9, 12))),
        cdc("U", datetime(2026, 12, 15, 10, 40), dict(by_cust[cust_id[individuals[2]["idx"]]], CLIENT_STATUS_CD="INACTIVE",
                                                      SRC_UPDT_TS=datetime(2026, 12, 15, 10, 40))),
        cdc("I", datetime(2026, 12, 15, 11, 5), client_row(extra[0], updated=datetime(2026, 12, 15, 11, 5))),
        cdc("I", datetime(2026, 12, 15, 14, 30), client_row(extra[1], updated=datetime(2026, 12, 15, 14, 30))),
    ]
    first_change = {k: v for k, v in cdc_d1[0].items() if k not in ("OP_CD", "CHANGE_TS")}
    cdc_d2 = [
        cdc("D", datetime(2026, 12, 16, 8, 2), client_row(extra[0], updated=datetime(2026, 12, 16, 8, 2))),
        cdc("U", datetime(2026, 12, 16, 9, 45), dict(first_change, MIDDLE_NM="J",
                                                     SRC_UPDT_TS=datetime(2026, 12, 16, 9, 45))),
        cdc("U", datetime(2026, 12, 16, 13, 20), dict(by_cust[cust_id[businesses[0]["idx"]]],
                                                      ORG_NM=fake.company().upper(), SRC_UPDT_TS=datetime(2026, 12, 16, 13, 20))),
    ]

    return {
        "LEGACY_CUSTOMER_20261213.xlsx": pd.DataFrame(legacy_cust),
        "LEGACY_ACCOUNT_REL_20261213.xlsx": pd.DataFrame(legacy_rel),
        "CM_CLIENT_20261214.xlsx": pd.DataFrame(cm_client),
        "CM_CLIENT_CDC_20261215.xlsx": pd.DataFrame(cdc_d1),
        "CM_CLIENT_CDC_20261216.xlsx": pd.DataFrame(cdc_d2),
        "CM_ADDRESS_20261214.xlsx": pd.DataFrame(cm_address),
        "CM_RELATIONSHIP_20261214.xlsx": pd.DataFrame(cm_rel),
        "CM_XREF_20261214.xlsx": pd.DataFrame(cm_xref),
    }

# ---------------------------------------------------------------------------
# 3. CARDS: "Title Case" headers, own Customer Number as the customer ID, tax ID stored as a NUMBER (so leading zeros vanish),
#    zip stored as a number too, real Excel datetimes
# ---------------------------------------------------------------------------
CARD_PRODUCTS = [
    ("CC", "CC-RWD", "REWARDS VISA"),
    ("CC", "CC-SEC", "SECURED MASTERCARD"),
    ("CC", "CC-TRV", "TRAVEL VISA SIGNATURE"),
]


def build_cards():
    rows = []
    card_parties = individuals[20:60]
    cust_no = {p["idx"]: "C" + str(7000000 + n) for n, p in enumerate(card_parties)}

    def card_row(p, card_acct, prod, role, updated, status="OPEN", active="Y", address=None, city=None):
        return {
            "Customer Number": cust_no[p["idx"]],
            "First Name": p["first"],
            "Last Name": p["last"],
            "Street Address": address or p["address"],
            "City": city or p["city"],
            "State": p["state"],
            "Postal Code": int(p["zip"]),           # 07030 becomes 7030 in Excel
            "Tax ID": int(p["tax_id"]),             # 000123456 becomes 123456 in Excel
            "Active Flag": active,
            "Card Account": acct_no(4, 16),
            "Product Code": prod[0],
            "Sub Product Code": prod[1],
            "Product Name": prod[2],
            "Account Status": status,
            "Role": role,
            "Last Updated": updated,
        }

    for p in card_parties:
        prod = rng.choice(CARD_PRODUCTS)
        status = rng.choice(["OPEN"] * 8 + ["CLOSED"])
        rows.append(card_row(p, None, prod, "PRIMARY", rand_date("2026-01-01", "2026-11-30"),
                             status=status, active="Y" if status == "OPEN" else "N"))

    # Authorized users: a second person on someone else's card (same card number)
    authorized_users = individuals[65:70] + [individuals[0]]
    for k, au in enumerate(authorized_users):
        owner_row = rows[k]
        if au["idx"] not in cust_no:
            cust_no[au["idx"]] = "C" + str(7100000 + k)
        r = card_row(au, None, (owner_row["Product Code"], owner_row["Sub Product Code"], owner_row["Product Name"]),
                     "AUTHORIZED USER", owner_row["Last Updated"])
        r["Card Account"] = owner_row["Card Account"]
        rows.append(r)

    # Planted: cards still holds an older address for three people who moved in December
    for r in rows:
        if r["Customer Number"] in {cust_no[individuals[k]["idx"]] for k in (20, 21, 22)}:
            r["Street Address"] = fake.street_address()
            r["Last Updated"] = datetime(2026, 6, 1, 9, 30)

    # Planted: tax ID missing ("N/A") on one card
    rows[12]["Tax ID"] = "N/A"

    return pd.DataFrame(rows)


# ---------------------------------------------------------------------------
# 4. LOANS: lower_snake headers, SSN with spaces, own party_ref as the customer ID
# ---------------------------------------------------------------------------
LOAN_PRODUCTS = [
    ("MTG", "MTG-30F", "30 YEAR FIXED MORTGAGE"),
    ("MTG", "MTG-15F", "15 YEAR FIXED MORTGAGE"),
    ("AUTO", "AUTO-NEW", "NEW AUTO LOAN"),
    ("HELOC", "HELOC-VAR", "HOME EQUITY LINE OF CREDIT"),
]
BUSINESS_LOAN = ("CRE", "CRE-TERM", "COMMERCIAL REAL ESTATE TERM LOAN")


def build_loans():
    rows = []
    loan_parties = individuals[40:65] + businesses[3:6]
    party_ref = {p["idx"]: "LP" + str(30000 + n) for n, p in enumerate(loan_parties)}

    def loan_row(p, loan_id, prod, role):
        is_bus = p["party_type"] == "BUSINESS"
        status = rng.choice(["CURRENT"] * 7 + ["DELINQUENT", "PAID_OFF"])
        return {
            "loan_id": loan_id,
            "party_ref": party_ref[p["idx"]],
            "borrower_name": full_name(p),
            "borrower_type": "BUSINESS" if is_bus else "INDIVIDUAL",
            "addr1": p["address"],
            "town": p["city"],
            "state_cd": p["state"],
            "zip5": p["zip"],
            "tin": p["tax_id"][:3] + " " + p["tax_id"][3:5] + " " + p["tax_id"][5:],
            "tin_type": "EIN" if is_bus else "SSN",
            "is_active": 0 if status == "PAID_OFF" else 1,
            "product": prod[0],
            "subproduct": prod[1],
            "product_desc": prod[2],
            "loan_status": status,
            "borrower_role": role,
            "origination_date": rand_date("2015-01-01", "2025-12-31"),
            "modified_ts": rand_date("2026-01-01", "2026-12-14"),
        }

    for p in loan_parties:
        prod = BUSINESS_LOAN if p["party_type"] == "BUSINESS" else rng.choice(LOAN_PRODUCTS)
        rows.append(loan_row(p, "LN" + str(80000000 + len(rows)), prod, "BORROWER"))

    # Co-borrowers on mortgages
    for k in range(4):
        primary = rows[k]
        co = individuals[50 + k]
        r = loan_row(co, primary["loan_id"], (primary["product"], primary["subproduct"], primary["product_desc"]), "CO-BORROWER")
        rows.append(r)

    # Planted: a loan status nobody has mapped yet
    rows[6]["loan_status"] = "CHARGED_OFF"

    # Planted: a row with no party_ref (source customer ID) and no tax ID: cannot be keyed
    orphan = loan_row(individuals[64], "LN" + str(80000000 + len(rows)), LOAN_PRODUCTS[2], "BORROWER")
    orphan["tin"] = ""
    orphan["party_ref"] = ""
    orphan["borrower_name"] = "UNKNOWN APPLICANT"
    rows.append(orphan)

    return pd.DataFrame(rows)


# ---------------------------------------------------------------------------
# 5. WEALTH: a brand new source, NO mapping file yet. Used to demo suggest_mapping.py
# ---------------------------------------------------------------------------
def build_wealth():
    rows = []
    for n, p in enumerate(individuals[5:17]):
        status = rng.choice(["Open", "Open", "Open", "Closed"])
        rows.append({
            "ClientID": "WM" + str(9000 + n),
            "Client Name": full_name(p),
            "Residential Address": p["address"],
            "City/Town": p["city"],
            "State/Province": p["state"],
            "ZIP": p["zip"],
            "SSN/EIN": ssn_dashed(p["tax_id"]),
            "Client Status": "Active" if status == "Open" else "Inactive",
            "Portfolio No": "PF" + acct_no(6, 8),
            "Prod Cd": "INV",
            "Sub Prod Cd": rng.choice(["INV-MGD", "INV-SDB", "INV-IRA"]),
            "Product Desc": rng.choice(["MANAGED PORTFOLIO", "SELF DIRECTED BROKERAGE", "TRADITIONAL IRA"]),
            "Portfolio Status": status,
            "Ownership Type": rng.choice(["Owner", "Owner", "Joint Owner"]),
            "Last Maint Date": rand_date("2026-03-01", "2026-12-14"),
        })
    return pd.DataFrame(rows)


def main():
    LANDING.mkdir(exist_ok=True)
    for old in LANDING.glob("*.xlsx"):
        old.unlink()

    files = build_platform()          # must run first: it moves some people to a new address
    files.update({
        "CARDS_20261215.xlsx": build_cards(),
        "LOANS_20261215.xlsx": build_loans(),
        "WEALTH_20261215.xlsx": build_wealth(),
    })
    for name, df in files.items():
        df.to_excel(LANDING / name, index=False, sheet_name="Sheet1")
        print("wrote landing/{:<34} {:>4} rows, {:>2} columns".format(name, len(df), len(df.columns)))


if __name__ == "__main__":
    main()
