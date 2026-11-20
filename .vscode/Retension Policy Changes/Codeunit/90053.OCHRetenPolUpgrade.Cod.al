codeunit 90053 "OCH Reten. Pol. Upgrade"
{
    Subtype = Upgrade;
    Access = Internal;

    trigger OnUpgradePerCompany()
    var
        UpgradeTag: Codeunit "Upgrade Tag";
        OCHRetenPolMgt: Codeunit "OCH Reten. Pol. Mgt.";
    begin
        if UpgradeTag.HasUpgradeTag(GetRetenPolUpgradeTag()) then
            exit;

        OCHRetenPolMgt.AddAllowedTables();

        UpgradeTag.SetUpgradeTag(GetRetenPolUpgradeTag());
    end;

    local procedure GetRetenPolUpgradeTag(): Code[250]
    begin
        exit('ROBOSOL-OCHANNEL-RETENPOL-20261118');
    end;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Upgrade Tag", 'OnGetPerCompanyUpgradeTags', '', false, false)]
    local procedure RegisterPerCompanyUpgradeTags(var PerCompanyUpgradeTags: List of [Code[250]])
    begin
        PerCompanyUpgradeTags.Add(GetRetenPolUpgradeTag());
    end;
}
