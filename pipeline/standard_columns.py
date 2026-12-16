"""
The standard (canonical) layout every source is mapped to.

This is the single source of truth for:
  - build_staging.py   (which columns a mapping may use, and how each is cleaned)
  - suggest_mapping.py (what Claude is asked to map to)

kind tells build_staging.py which cleaning macro to apply:
  id         trim + upper
  text       trim + upper
  tax_id     digits only, left-padded to 9 (Excel drops leading zeros)
  zip        digits only, first 5, left-padded to 5
  code       source values translated with a value_map in the mapping file
  date       parsed with a date_format in the mapping file, kept as DATE
  timestamp  parsed with a date_format in the mapping file, kept as TIMESTAMP
"""

STANDARD_COLUMNS = [
    {"name": "source_customer_id", "kind": "id", "required": True,
     "description": "The customer ID this source sends. Becomes the party key together with the source system name."},
    {"name": "legacy_customer_id", "kind": "id", "required": False,
     "description": "Customer ID in the legacy customer system, when the source still carries it. "
                    "Kept as a cross-reference, never used as the key."},
    {"name": "party_type", "kind": "code", "required": False,
     "allowed": ["INDIVIDUAL", "BUSINESS"],
     "description": "Person or business (also called customer type or entity type)."},
    {"name": "full_name", "kind": "text", "required": False,
     "description": "Whole name in one column (person or business name)."},
    {"name": "first_name", "kind": "text", "required": False,
     "description": "Given name, when the source splits the name."},
    {"name": "last_name", "kind": "text", "required": False,
     "description": "Family name, when the source splits the name."},
    {"name": "address_line_1", "kind": "text", "required": False,
     "description": "Street address."},
    {"name": "city", "kind": "text", "required": False, "description": "City or town."},
    {"name": "state", "kind": "text", "required": False, "description": "State code."},
    {"name": "postal_code", "kind": "zip", "required": False, "description": "ZIP or postal code."},
    {"name": "tax_id", "kind": "tax_id", "required": False,
     "description": "SSN, ITIN or EIN (any tax identification number)."},
    {"name": "customer_status", "kind": "code", "required": False,
     "allowed": ["ACTIVE", "INACTIVE"],
     "description": "Whether the customer is active or inactive in this source."},
    {"name": "account_number", "kind": "id", "required": True,
     "description": "Account, card, loan or portfolio number."},
    {"name": "account_source_system", "kind": "id", "required": False,
     "description": "System that holds the account, when it is not the system that sent the customer "
                    "(for example deposit accounts sent by the customer platform). Usually left unmapped."},
    {"name": "product_id", "kind": "id", "required": False, "description": "Product code."},
    {"name": "sub_product_id", "kind": "id", "required": False, "description": "Sub product code."},
    {"name": "product_description", "kind": "text", "required": False, "description": "Product name or description."},
    {"name": "account_status", "kind": "code", "required": False,
     "allowed": ["ACTIVE", "INACTIVE"],
     "description": "Whether the account is open/active or closed/inactive."},
    {"name": "relationship_role", "kind": "code", "required": False,
     "allowed": ["PRIMARY", "JOINT", "TRUSTEE", "GUARANTOR", "POWER_OF_ATTORNEY", "AUTHORIZED_USER", "BENEFICIARY"],
     "description": "How the customer relates to the account (owner, joint, trustee, guarantor, power of attorney, "
                    "authorized user, beneficiary)."},
    {"name": "open_date", "kind": "date", "required": False, "description": "Date the account was opened."},
    {"name": "relationship_start_date", "kind": "date", "required": False,
     "description": "Date this customer's relationship to the account started."},
    {"name": "modified_date", "kind": "timestamp", "required": True,
     "description": "When the source last changed this record. Used to pick the newest version."},
]

BY_NAME = {c["name"]: c for c in STANDARD_COLUMNS}
NAMES = [c["name"] for c in STANDARD_COLUMNS]
REQUIRED = [c["name"] for c in STANDARD_COLUMNS if c["required"]]
CODE_COLUMNS = [c["name"] for c in STANDARD_COLUMNS if c["kind"] == "code"]
DATE_COLUMNS = [c["name"] for c in STANDARD_COLUMNS if c["kind"] in ("date", "timestamp")]
