.pragma library

/** What Translate can translate into: locale code and the English name that goes to the model. */
var ALL = [
    ["ar", "Arabic"], ["bg", "Bulgarian"], ["zh", "Chinese (Simplified)"], ["zh_TW", "Chinese (Traditional)"], ["hr", "Croatian"],
    ["cs", "Czech"], ["da", "Danish"], ["nl", "Dutch"], ["en", "English"], ["fi", "Finnish"], ["fr", "French"], ["de", "German"],
    ["el", "Greek"], ["he", "Hebrew"], ["hi", "Hindi"], ["hu", "Hungarian"], ["id", "Indonesian"], ["it", "Italian"], ["ja", "Japanese"],
    ["ko", "Korean"], ["nb", "Norwegian"], ["fa", "Persian"], ["pl", "Polish"], ["pt", "Portuguese"], ["ro", "Romanian"], ["ru", "Russian"],
    ["sk", "Slovak"], ["es", "Spanish"], ["sv", "Swedish"], ["ta", "Tamil"], ["th", "Thai"], ["tr", "Turkish"], ["uk", "Ukrainian"], ["vi", "Vietnamese"]
];

/** The name for a locale such as "en_GB"; English for one that is not in the list, "C" included. */
function forLocale(locale) {
    var full = String(locale || "").replace("-", "_").split(".")[0];
    if (/^zh_(TW|HK|MO|Hant)/.test(full))
        full = "zh_TW";
    if (/^(no|nn)(_|$)/.test(full))
        full = "nb";
    var hit = ALL.find(function (l) { return l[0] === full; }) || ALL.find(function (l) { return l[0] === full.split("_")[0]; });
    return hit ? hit[1] : "English";
}

/** Choices for a dropdown, the system's own language first. */
function options(locale) {
    return [{ label: "System language (" + forLocale(locale) + ")", value: "" }]
        .concat(ALL.map(function (l) { return { label: l[1], value: l[1] }; }));
}
