// Generated from the Rails app's config/currencies.yml. One currency per line:
// code|name|priority|symbol|separator|delimiter|format|precision
let currencyTable = """
USD|United States Dollar|1|$|.|,|%u%n|2
EUR|Euro|2|€|,|.|%u%n|2
GBP|British Pound|3|£|.|,|%u%n|2
AUD|Australian Dollar|4|$|.|,|%u%n|2
CAD|Canadian Dollar|5|$|.|,|%u%n|2
JPY|Japanese Yen|6|¥|.|,|%u%n|0
BYR|Belarusian Ruble|50|Br|,| |%n %u|0
SAR|Saudi Riyal|100|ر.س|.|,|%u%n|2
SBD|Solomon Islands Dollar|100|$|.|,|%n %u|2
SCR|Seychellois Rupee|100|₨|.|,|%n %u|2
SDG|Sudanese Pound|100|£|.|,|%u%n|2
SEK|Swedish Krona|100|kr|,| |%n %u|2
SGD|Singapore Dollar|100|$|.|,|%u%n|2
SHP|Saint Helenian Pound|100|£|.|,|%n %u|2
SKK|Slovak Koruna|100|Sk|.|,|%u%n|2
SLE|New Leone|100|Le|.|,|%n %u|2
SLL|Sierra Leonean Leone|100|Le|.|,|%n %u|2
SOS|Somali Shilling|100|Sh|.|,|%n %u|2
SRD|Surinamese Dollar|100|$|.|,|%n %u|2
SSP|South Sudanese Pound|100|£|.|,|%n %u|2
STD|São Tomé and Príncipe Dobra|100|Db|.|,|%n %u|2
STN|São Tomé and Príncipe Second Dobra|100|Db|.|,|%n %u|2
SVC|Salvadoran Colón|100|₡|.|,|%u%n|2
SYP|Syrian Pound|100|£S|.|,|%n %u|2
SZL|Swazi Lilangeni|100|E|.|,|%u%n|2
XBC|European Unit of Account 9|100||.|,|%n %u|0
MVR|Maldivian Rufiyaa|100|MVR|.|,|%n %u|2
MWK|Malawian Kwacha|100|MK|.|,|%n %u|2
MXN|Mexican Peso|100|$|.|,|%u%n|2
MYR|Malaysian Ringgit|100|RM|.|,|%u%n|2
MZN|Mozambican Metical|100|MTn|,|.|%u%n|2
NAD|Namibian Dollar|100|$|.|,|%n %u|2
NGN|Nigerian Naira|100|₦|.|,|%u%n|2
NIO|Nicaraguan Córdoba|100|C$|.|,|%u%n|2
NOK|Norwegian Krone|100|kr|,|.|%n %u|2
NPR|Nepalese Rupee|100|Rs.|.|,|%u%n|2
NZD|New Zealand Dollar|100|$|.|,|%u%n|2
OMR|Omani Rial|100|ر.ع.|.|,|%u%n|3
PAB|Panamanian Balboa|100|B/.|.|,|%u%n|2
PEN|Peruvian Sol|100|S/|,|.|%u%n|2
PGK|Papua New Guinean Kina|100|K|.|,|%n %u|2
PHP|Philippine Peso|100|₱|.|,|%u%n|2
PKR|Pakistani Rupee|100|₨|.|,|%u%n|2
PLN|Polish Złoty|100|zł|,| |%n %u|2
PYG|Paraguayan Guaraní|100|₲|.|,|%u%n|0
QAR|Qatari Riyal|100|ر.ق|.|,|%n %u|2
RON|Romanian Leu|100|Lei|,|.|%n %u|2
RSD|Serbian Dinar|100|РСД|.|,|%u%n|2
RUB|Russian Ruble|100|₽|,|.|%n %u|2
RWF|Rwandan Franc|100|FRw|.|,|%n %u|0
XBD|European Unit of Account 17|100||.|,|%n %u|0
XCD|East Caribbean Dollar|100|$|.|,|%u%n|2
XDR|Special Drawing Rights|100|SDR|.|,|%n %u|0
XOF|West African Cfa Franc|100|Fr|.|,|%n %u|0
XPD|Palladium|100|oz t|.|,|%n %u|0
XPF|Cfp Franc|100|Fr|.|,|%n %u|0
XPT|Platinum|100|oz t|.|,|%n %u|0
XTS|Codes specifically reserved for testing purposes|100||.|,|%n %u|0
YER|Yemeni Rial|100|﷼|.|,|%n %u|2
ZAR|South African Rand|100|R|,| |%u%n|2
ZMK|Zambian Kwacha|100|ZK|.|,|%n %u|2
ZMW|Zambian Kwacha|100|K|.|,|%u%n|2
BTC|Bitcoin|100|₿|.|,|%u%n|8
JEP|Jersey Pound|100|£|.|,|%u%n|2
GGP|Guernsey Pound|100|£|.|,|%u%n|2
IMP|Isle of Man Pound|100|£|.|,|%u%n|2
XFU|UIC Franc|100||.|,|%u%n|2
GBX|British Penny|100||.|,|%u%n|0
CNH|Chinese Renminbi Yuan Offshore|100|¥|.|,|%u%n|2
USDC|USD Coin|100|USDC|.|,|%u%n|2
THB|Thai Baht|100|฿|.|,|%u%n|2
TJS|Tajikistani Somoni|100|ЅМ|.|,|%n %u|2
TMT|Turkmenistani Manat|100|T|.|,|%n %u|2
TND|Tunisian Dinar|100|د.ت|.|,|%n %u|3
TOP|Tongan Paʻanga|100|T$|.|,|%u%n|2
TRY|Turkish Lira|100|₺|,|.|%u%n|2
TTD|Trinidad and Tobago Dollar|100|$|.|,|%n %u|2
TWD|New Taiwan Dollar|100|$|.|,|%u%n|2
TZS|Tanzanian Shilling|100|Sh|.|,|%u%n|2
UAH|Ukrainian Hryvnia|100|₴|.|,|%n %u|2
UGX|Ugandan Shilling|100|USh|.|,|%n %u|0
UYU|Uruguayan Peso|100|$U|,|.|%u%n|2
UZS|Uzbekistan Som|100|so'm|.|,|%n %u|2
VES|Venezuelan Bolívar Soberano|100|Bs|,|.|%u%n|2
VND|Vietnamese Đồng|100|₫|,|.|%n %u|0
VUV|Vanuatu Vatu|100|Vt|.|,|%u%n|0
WST|Samoan Tala|100|T|.|,|%n %u|2
XAF|Central African Cfa Franc|100|CFA|.|,|%n %u|0
XAG|Silver (Troy Ounce)|100|oz t|.|,|%n %u|0
XAU|Gold (Troy Ounce)|100|oz t|.|,|%n %u|0
XBA|European Composite Unit|100||.|,|%n %u|0
XBB|European Monetary Unit|100||.|,|%n %u|0
BYN|Belarusian Ruble|100|Br|,| |%n %u|2
BZD|Belize Dollar|100|$|.|,|%u%n|2
CDF|Congolese Franc|100|Fr|.|,|%n %u|2
CHF|Swiss Franc|100|CHF|.|,|%u %n|2
CLF|Unidad de Fomento|100|UF|,|.|%u%n|4
CLP|Chilean Peso|100|$|,|.|%u%n|0
CNY|Chinese Renminbi Yuan|100|¥|.|,|%u%n|2
COP|Colombian Peso|100|$|,|.|%u%n|2
CRC|Costa Rican Colón|100|₡|,|.|%u%n|2
CUC|Cuban Convertible Peso|100|$|.|,|%n %u|2
CUP|Cuban Peso|100|$|.|,|%u%n|2
CVE|Cape Verdean Escudo|100|$|.|,|%n %u|2
CZK|Czech Koruna|100|Kč|,| |%n %u|2
DJF|Djiboutian Franc|100|Fdj|.|,|%n %u|0
DKK|Danish Krone|100|kr.|,|.|%n %u|2
DOP|Dominican Peso|100|$|.|,|%u%n|2
DZD|Algerian Dinar|100|د.ج|.|,|%n %u|2
EGP|Egyptian Pound|100|ج.م|.|,|%u%n|2
ERN|Eritrean Nakfa|100|Nfk|.|,|%n %u|2
ETB|Ethiopian Birr|100|Br|.|,|%n %u|2
FJD|Fijian Dollar|100|$|.|,|%n %u|2
KHR|Cambodian Riel|100|៛|.|,|%n %u|2
AED|United Arab Emirates Dirham|100|د.إ|.|,|%n %u|2
AFN|Afghan Afghani|100|؋|.|,|%n %u|2
ALL|Albanian Lek|100|L|.|,|%n %u|2
AMD|Armenian Dram|100|֏|.|,|%n %u|2
ANG|Netherlands Antillean Gulden|100|ƒ|,|.|%u%n|2
AOA|Angolan Kwanza|100|Kz|.|,|%n %u|2
ARS|Argentine Peso|100|$|,|.|%u%n|2
AWG|Aruban Florin|100|ƒ|.|,|%n %u|2
AZN|Azerbaijani Manat|100|₼|.|,|%u%n|2
BAM|Bosnia and Herzegovina Convertible Mark|100|КМ|.|,|%u%n|2
BBD|Barbadian Dollar|100|$|.|,|%u%n|2
BDT|Bangladeshi Taka|100|৳|.|,|%u%n|2
BGN|Bulgarian Lev|100|лв.|.|,|%n %u|2
BHD|Bahraini Dinar|100|د.ب|.|,|%u%n|3
BIF|Burundian Franc|100|Fr|.|,|%n %u|0
BMD|Bermudian Dollar|100|$|.|,|%u%n|2
BND|Brunei Dollar|100|$|.|,|%u%n|2
BOB|Bolivian Boliviano|100|Bs.|.|,|%u%n|2
BRL|Brazilian Real|100|R$|,|.|%u%n|2
BSD|Bahamian Dollar|100|$|.|,|%u%n|2
BTN|Bhutanese Ngultrum|100|Nu.|.|,|%n %u|2
BWP|Botswana Pula|100|P|.|,|%u%n|2
KMF|Comorian Franc|100|Fr|.|,|%n %u|0
KPW|North Korean Won|100|₩|.|,|%n %u|2
KRW|South Korean Won|100|₩|.|,|%u%n|0
KWD|Kuwaiti Dinar|100|د.ك|.|,|%u%n|3
KYD|Cayman Islands Dollar|100|$|.|,|%u%n|2
KZT|Kazakhstani Tenge|100|₸|.|,|%n %u|2
LAK|Lao Kip|100|₭|.|,|%n %u|2
LBP|Lebanese Pound|100|ل.ل|.|,|%u%n|2
LKR|Sri Lankan Rupee|100|₨|.|,|%n %u|2
LRD|Liberian Dollar|100|$|.|,|%n %u|2
LSL|Lesotho Loti|100|L|.|,|%n %u|2
LYD|Libyan Dinar|100|ل.د|.|,|%n %u|3
MAD|Moroccan Dirham|100|د.م.|.|,|%n %u|2
MDL|Moldovan Leu|100|L|.|,|%n %u|2
MGA|Malagasy Ariary|100|Ar|.|,|%u%n|1
MKD|Macedonian Denar|100|ден|.|,|%n %u|2
MMK|Myanmar Kyat|100|K|.|,|%n %u|2
MNT|Mongolian Tögrög|100|₮|.|,|%n %u|2
MOP|Macanese Pataca|100|P|.|,|%n %u|2
MRU|Mauritanian Ouguiya|100|UM|.|,|%n %u|1
MUR|Mauritian Rupee|100|₨|.|,|%u%n|2
FKP|Falkland Pound|100|£|.|,|%n %u|2
GEL|Georgian Lari|100|₾|.|,|%n %u|2
GHS|Ghanaian Cedi|100|₵|.|,|%u%n|2
GIP|Gibraltar Pound|100|£|.|,|%u%n|2
GMD|Gambian Dalasi|100|D|.|,|%n %u|2
GNF|Guinean Franc|100|Fr|.|,|%n %u|0
GTQ|Guatemalan Quetzal|100|Q|.|,|%u%n|2
GYD|Guyanese Dollar|100|$|.|,|%n %u|2
HKD|Hong Kong Dollar|100|$|.|,|%u%n|2
HNL|Honduran Lempira|100|L|.|,|%u%n|2
HTG|Haitian Gourde|100|G|.|,|%n %u|2
HUF|Hungarian Forint|100|Ft|,| |%n %u|0
IDR|Indonesian Rupiah|100|Rp|,|.|%u%n|2
ILS|Israeli New Sheqel|100|₪|.|,|%u%n|2
INR|Indian Rupee|100|₹|.|,|%u%n|2
IQD|Iraqi Dinar|100|ع.د|.|,|%n %u|3
IRR|Iranian Rial|100|﷼|.|,|%u%n|2
ISK|Icelandic Króna|100|kr.|,|.|%n %u|0
JMD|Jamaican Dollar|100|$|.|,|%u%n|2
JOD|Jordanian Dinar|100|د.ا|.|,|%u%n|3
KES|Kenyan Shilling|100|KSh|.|,|%u%n|2
KGS|Kyrgyzstani Som|100|som|.|,|%n %u|2
"""
