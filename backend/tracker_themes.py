"""Your sectors for the Sector Tracker: the sectors, companies, columns and
Q2 FY27 winners from the course slides you follow (Dec 2026). The app fills
every number from each company's own concalls and results, and picks its own
winner each new quarter; your Q2 list is kept alongside.

NSE SME companies are tracked like the rest (half-yearly results). Companies
listed only on BSE / BSE SME aren't in the app and are listed by name only.
"""
from __future__ import annotations

from typing import Dict, List

STORES = ("storeAdd", "Store expansion")
STORE_COUNT = ("stores", "Current store count")
SSSG = ("sssg", "Same-store sales growth")
HEDGE = ("hedge", "Gold hedging %")
STUD = ("stud", "Studded ratio")
CAPEX = ("capex", "Capex / capacity status")
BEDS = ("beds", "Bed capacity expansion")
ARPOB = ("arpob", "ARPOB growth")
VOLUME = ("volume", "Volume growth")
VAP = ("vap", "Value-added products share")
ORDER = ("orderBook", "Order book")
CAPACITY = ("capacity", "Capacity expansion")
EXPORTS = ("exports", "US / export share")
UNITS = ("units", "Units sold / target")
DEALS = ("deals", "Deal wins / dollar growth")
AUM = ("aum", "AUM growth")
LOANS = ("loans", "Loan book growth")
ASSET = ("asset", "Asset quality trend")
ROA = ("roa", "RoA trend")
ROE = ("roe", "ROE trend")
SHARE = ("share", "Market share")
NONBROKING = ("nonBroking", "Non-broking revenue share")
PROFIT = ("profit", "Margin / profit path")

# winners: symbols in the app, or names for companies not in the app.
SECTORS: List[Dict] = [
    dict(id="jewellery-retail", name="Jewellery Retailing", kpis=[STORES, SSSG, HEDGE, STUD],
         symbols=["TITAN", "KALYANKJIL", "PNGJL", "SENCO", "BLUESTONE"],
         winners=["KALYANKJIL", "PNGJL", "BLUESTONE"]),
    dict(id="diamond-jewellery", name="Natural Diamond Jewellery", tag="Only listed player", kpis=[STORES, STORE_COUNT],
         symbols=["PNGSREVA"], winners=["PNGSREVA"],
         note="Nothing is buy & hold: this quarter's winner can drop out next quarter. Redo after every result."),
    dict(id="jewellery-mfg", name="Jewellery Manufacturing", kpis=[CAPEX, HEDGE],
         symbols=["SKYGOLD", "SHANTIGOLD", "SHRINGARMS", "DEEPA"], winners=["SKYGOLD", "DEEPA"]),
    dict(id="value-fashion", name="Value Fashion Retailing", kpis=[STORES, SSSG],
         symbols=["TRENT", "VMART", "V2RETAIL", "STYLEBAAZA"], winners=["V2RETAIL"],
         note="Q3 FY27 sales growth, SSSG and revenue per sq ft decide if V2 stays aggressive in FY28."),
    dict(id="watch-retail", name="Watch Retailing", kpis=[("online", "E-commerce growth")],
         symbols=["ETHOSLTD", "TIMEX"], winners=["TIMEX"],
         note="Ethos isn't holding concalls or giving clarity on when margins expand."),
    dict(id="electronics-retail", name="Electronics Retailing", kpis=[STORES, STORE_COUNT],
         symbols=["SSRETAIL", "EMIL", "AVL"], winners=["SSRETAIL"]),
    dict(id="fmcg-domestic", name="FMCG – Domestic", kpis=[CAPEX],
         symbols=["KRISHIVAL", "ANNAPURNA", "HOACFOODS"], winners=[],
         note="Both missed Q2 guidance; watch Q3-Q4 FY27. HOAC Foods (SME) keeps growing 60-70%."),
    dict(id="fmcg-exports", name="FMCG – Exports", kpis=[CAPEX],
         symbols=["VINCOFE", "MANORAMA"], winners=["VINCOFE", "MANORAMA"],
         note="New capex must go live on time in FY28 to keep growth high."),
    dict(id="dairy", name="Dairy Products", kpis=[VOLUME, VAP],
         symbols=["PARAGMILK", "MILKYMIST"], winners=["MILKYMIST"]),
    dict(id="hospitals", name="Hospitals", kpis=[BEDS, ARPOB],
         symbols=["YATHARTH", "PARKHOSPS", "MEDANTA", "MAXHEALTH"], winners=["YATHARTH", "PARKHOSPS", "MEDANTA"]),
    dict(id="paints", name="Paints", tag="Strong headwind", kpis=[VOLUME],
         symbols=["SIRCA"], winners=[],
         note="No 25%+ grower in paints now; Sirca grows 20%+ but faces raw-material margin pressure."),
    dict(id="pharma-cdmo", name="Pharma – CDMO & Peptide", tag="Heavy capex", kpis=[CAPEX],
         symbols=["KPL", "SAKAR", "ONESOURCE", "SENORES", "INNOVACAP"], winners=["KPL", "SAKAR", "ONESOURCE"]),
    dict(id="wires-cables", name="Wires & Cables", tag="Temporary headwinds", kpis=[VOLUME],
         symbols=["POLYCAB", "KEI", "RRKABEL", "VMARCIND"], winners=["VMARCIND"]),
    dict(id="data-centre", name="AI & Data Centre Ancillary", tag="Huge capex going on", kpis=[CAPEX],
         symbols=["STLTECH", "HFCL", "AEROFLEX", "E2E", "NETWEB"],
         winners=["STLTECH", "HFCL", "AEROFLEX", "E2E", "NETWEB"]),
    dict(id="casting-forging", name="Casting & Forging", kpis=[EXPORTS],
         symbols=["KARAMTARA"], others=["Simplex Castings (BSE only)"], winners=["KARAMTARA"]),
    dict(id="cnc", name="CNC Machines", kpis=[CAPACITY],
         symbols=["JYOTICNC", "MACPOWER"], winners=["MACPOWER"],
         note="Macpower's new capex must be live by Q2 FY28 to sustain growth."),
    dict(id="precision", name="Precision Engineering", tag="High margin, multi-sector", kpis=[ORDER],
         symbols=["MTARTECH", "UNIMECH", "RATNAVEER"], winners=["MTARTECH", "UNIMECH", "RATNAVEER"]),
    dict(id="auto-components", name="Automobile Components", kpis=[CAPACITY],
         symbols=["KROSS", "LUMAXTECH", "SJS", "SONACOMS"], winners=["KROSS", "SONACOMS", "LUMAXTECH"]),
    dict(id="ev", name="EV", kpis=[UNITS, CAPACITY],
         symbols=["ATHERENERG"], others=["Zelio E-Mobility (BSE SME)"],
         winners=["ATHERENERG", "Zelio E-Mobility (BSE SME)"]),
    dict(id="power-ancillary", name="Transformers & Power Ancillary", kpis=[ORDER],
         symbols=["ATLANTAELE", "KANOHAR", "TARIL"], winners=["KANOHAR"]),
    dict(id="ems", name="EMS", kpis=[ORDER],
         symbols=["KAYNES", "SYRMA", "PGEL"], winners=[],
         note="All EMS players had margin pressure from higher commodity prices; see Q3."),
    dict(id="it-services", name="IT Services", tag="Strong headwind", kpis=[DEALS],
         symbols=["COFORGE", "PERSISTENT", "TATATECH"], winners=["COFORGE", "TATATECH"]),
    dict(id="saas", name="SaaS (own IP products)", kpis=[("arr", "Recurring revenue growth")],
         symbols=["RATEGAIN", "NPST", "VGINFOTECH"], winners=["RATEGAIN", "NPST", "VGINFOTECH"]),
    dict(id="amc", name="Capital Market – AMC", tag="Cyclical business", lender=True, kpis=[AUM, SHARE],
         symbols=["ICICIAMC", "NAM-INDIA", "HDFCAMC", "SBIFUNDS"], winners=["NAM-INDIA"],
         note="Keep tracking in the coming quarters."),
    dict(id="broking", name="Capital Market – Broking", tag="Cyclical business", lender=True, kpis=[NONBROKING, SHARE],
         symbols=["GROWW", "ANGELONE", "ARSSBL"], winners=[],
         note="No broker earns 70%+ outside broking, so all get hit in a bad market cycle."),
    dict(id="wealth", name="Capital Market – Wealth Management", tag="Partially cyclical", lender=True, kpis=[AUM],
         symbols=["ANANDRATHI", "NUVAMA"], winners=["ANANDRATHI"],
         note="Anand Rathi in a consolidating market; Nuvama tends to do better in a bull run."),
    dict(id="banks", name="Universal Banks", lender=True, kpis=[ASSET, LOANS, ROA, ROE],
         symbols=["TMB", "KARURVYSYA", "DCBBANK", "IDFCFIRSTB"], winners=["KARURVYSYA"],
         note="No clear winner; Karur Vysya is less risky than Tamilnad Mercantile."),
    dict(id="nbfc", name="Universal NBFC", tag="Strong parent", lender=True, kpis=[ASSET, AUM, ROE],
         symbols=["BAJFINANCE", "CHOLAFIN", "POONAWALLA", "LTF", "PIRAMALFIN"], winners=["BAJFINANCE", "POONAWALLA"]),
    dict(id="msme-lenders", name="MSME Lenders", lender=True, kpis=[ASSET, AUM, ROE],
         symbols=["SBFC", "FEDFINA", "CGCL", "FIVESTAR", "AYE"], winners=["CGCL", "FEDFINA"],
         note="If gold-loan asset quality weakens in Q3, SBFC instead."),
    dict(id="housing-finance", name="Housing Finance", lender=True, kpis=[ASSET, AUM, ROE],
         symbols=["HOMEFIRST", "APTUS", "INDIASHLTR", "AADHARHFC"], winners=["HOMEFIRST", "INDIASHLTR"]),
    dict(id="microfinance", name="Microfinance NBFC", tag="Cyclical", lender=True, kpis=[ASSET, AUM, ROE],
         symbols=["ARMANFIN", "SATIN", "MUTHOOTMF", "CREDITACC"], winners=["ARMANFIN", "SATIN"]),
    dict(id="sfb", name="Small Finance Banks", lender=True, kpis=[ASSET, LOANS, ROA, ROE],
         symbols=["UJJIVANSFB", "UTKARSHBNK", "SURYODAY", "JSFB"], winners=[],
         note="Prefer microfinance NBFCs over small finance banks to play the MFI cycle."),
    dict(id="consumer-tech", name="New Age / Consumer Tech", kpis=[PROFIT],
         symbols=["ETERNAL", "PAYTM", "LENSKART", "NYKAA", "HONASA", "PWL", "RENTOMOJO", "SHADOWFAX",
                  "PINELABS", "CARTRADE"],
         winners=["PAYTM", "ETERNAL", "SHADOWFAX", "LENSKART", "PWL", "RENTOMOJO"],
         note="All doing well; your choices can differ."),
    dict(id="microcap", name="Microcaps", tag="Ultra high risk", kpis=[CAPEX],
         symbols=["GCHOTELS", "CHANDAN", "PRIMECAB", "OSELDEVICE", "BRANDMAN", "ANONDITA", "OBSCP",
                  "PURPLEUTED"], winners=[],
         others=["Shree Refrigerations (BSE SME)", "LT Elevator (BSE SME)", "Indo SMC (BSE SME)",
                 "Susan Electricals (BSE SME)", "Chatterbox Technologies (BSE SME)", "Zappfresh (BSE SME)",
                 "Exato Technologies (BSE SME)", "Airfloa Rail Technology (BSE SME)",
                 "MSafe Equipments (BSE SME)", "Concord Control Systems (BSE SME)"]),
    dict(id="misc", name="Miscellaneous", kpis=[],
         symbols=["THOMASCOTT", "CPPLUS", "ZAGGLE", "JSLL"], winners=[]),
]
YOUR_QUARTER = "Q2FY27"


def by_symbol() -> Dict[str, str]:
    """{symbol: sector id} for your sectors."""
    return {s: t["id"] for t in SECTORS for s in t["symbols"]}


# Names for NSE SME companies, shown before their first results load.
NAMES = {"HOACFOODS": "Hoac Foods India", "VMARCIND": "V-Marc India", "VGINFOTECH": "Virtual Galaxy Infotech",
         "GCHOTELS": "Grand Continent Hotels", "CHANDAN": "Chandan Healthcare", "PRIMECAB": "Prime Cable Industries",
         "OSELDEVICE": "Osel Devices", "BRANDMAN": "Brandman Retail", "ANONDITA": "Anondita Medicare",
         "OBSCP": "OBSC Perfection", "PURPLEUTED": "Purple United Sales"}
