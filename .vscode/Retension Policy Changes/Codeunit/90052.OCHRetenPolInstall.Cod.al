codeunit 90052 "OCH Reten. Pol. Install"
{
    Subtype = Install;
    Access = Internal;

    trigger OnInstallAppPerCompany()
    var
        OCHRetenPolMgt: Codeunit "OCH Reten. Pol. Mgt.";
    begin
        OCHRetenPolMgt.AddAllowedTables();
    end;
}
