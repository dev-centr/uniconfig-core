module uniconfig.core.form_model;

import uniconfig.core.tree;

/// Toolkit-neutral control kind for binders (Qt, GTK, dui, web, …).
enum FormControlKind
{
    sectionHeader,
    boolean_,
    choice,
    number,
    path,
    color,
    text,
    custom,
}

/// One render row — binders map this to native widgets.
struct FormRow
{
    FormControlKind kind;
    ConfigNode node;
    int depth;
    bool showIncludeToggle;
    string label;
    string widgetKind;
    string group;
    double minVal = double.nan;
    double maxVal = double.nan;
    double stepVal = double.nan;
    bool instantApply = true;
    bool restartRequired;
    string lifecycleStage;
    string lifecycleSince;
    string lifecycleUntil;
    string lifecycleSuccessor;
}

FormControlKind controlKind(const ConfigNode n)
{
    import std.json : JSONType;
    if (n.widgetKind.length && n.widgetKind != "stepper" && n.widgetKind != "switch"
        && n.widgetKind != "chips" && n.widgetKind != "combo" && n.widgetKind != "text"
        && n.widgetKind != "path" && n.widgetKind != "color")
        return FormControlKind.custom;
    if (n.children.length)
        return FormControlKind.sectionHeader;
    if (n.schemaType == "boolean" || n.value.type == JSONType.true_
            || n.value.type == JSONType.false_)
        return FormControlKind.boolean_;
    if (n.enumValues.length)
        return FormControlKind.choice;
    if (n.widgetKind == "path" || n.valueFormat == "path" || n.valueFormat == "directory")
        return FormControlKind.path;
    if (n.widgetKind == "color" || n.valueFormat == "color")
        return FormControlKind.color;
    if (n.schemaType == "number" || n.schemaType == "integer"
        || n.widgetKind == "stepper"
        || n.value.type == JSONType.integer || n.value.type == JSONType.uinteger
        || n.value.type == JSONType.float_)
        return FormControlKind.number;
    return FormControlKind.text;
}

string rowLabel(const ConfigNode n)
{
    string label = n.title.length ? n.title : n.key;
    if (n.required)
        label ~= " *";
    if (!n.fromFile && n.fromSchema)
        label ~= "  (unset)";
    return label;
}

FormRow[] flattenFormRows(ConfigNode root)
{
    FormRow[] rows;
    void walk(ConfigNode node, int depth)
    {
        foreach (c; node.children)
        {
            auto kind = controlKind(c);
            FormRow r;
            r.kind = kind;
            r.node = c;
            r.depth = depth;
            r.label = rowLabel(c);
            r.widgetKind = c.widgetKind;
            r.group = c.group;
            r.minVal = c.minVal;
            r.maxVal = c.maxVal;
            r.stepVal = c.stepVal;
            r.instantApply = c.instantApply;
            r.restartRequired = c.restartRequired;
            r.lifecycleStage = c.lifecycleStage;
            r.lifecycleSince = c.lifecycleSince;
            r.lifecycleUntil = c.lifecycleUntil;
            r.lifecycleSuccessor = c.lifecycleSuccessor;
            if (kind == FormControlKind.sectionHeader)
            {
                r.showIncludeToggle = false;
                rows ~= r;
                walk(c, depth + 1);
                continue;
            }
            r.showIncludeToggle = c.fromSchema && !c.fromFile
                && c.lifecycleStage != "expired" && c.lifecycleStage != "hidden";
            rows ~= r;
        }
    }
    if (root !is null)
        walk(root, 0);
    return rows;
}

unittest
{
    import std.json : JSONValue;
    auto root = nodeFromJson(JSONValue(["a": JSONValue(true)]));
    auto rows = flattenFormRows(root);
    assert(rows.length == 1);
    assert(rows[0].kind == FormControlKind.boolean_);
}
