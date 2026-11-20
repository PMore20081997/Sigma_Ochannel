codeunit 90051 "OCH Reten. Pol. Mgt."
{
    Access = Internal;

    procedure AddAllowedTables()
    var
        RetenPolAllowedTables: Codeunit "Reten. Pol. Allowed Tables";
        HandledInterimSalesHeader: Record "Handled Interim Sales Header";
        HandledInterimSalesLine: Record "Handled Interim Sales Line";
    begin
        // Header and Line use the SAME date field + minimum so they are deleted together (no orphans)
        RetenPolAllowedTables.AddAllowedTable(
            Database::"Handled Interim Sales Header",
            HandledInterimSalesHeader.FieldNo(SystemCreatedAt),
            30);

        RetenPolAllowedTables.AddAllowedTable(
            Database::"Handled Interim Sales Line",
            HandledInterimSalesLine.FieldNo(SystemCreatedAt),
            30);
    end;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Reten. Pol. Allowed Tables", 'OnRefreshAllowedTables', '', false, false)]
    local procedure OnRefreshAllowedTables()
    begin
        AddAllowedTables();
    end;
}
