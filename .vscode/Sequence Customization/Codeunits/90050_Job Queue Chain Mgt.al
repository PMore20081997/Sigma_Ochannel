codeunit 90050 "Job Queue Chain Mgt."
{
    //Job Queue chain within the same Job Queue Category++
    //Order of the chain is maintained in "Chain Sequence No." on Job Queue Entry (0 = Not part of the chain)
    //If any earlier job in the chain is in Error, the later job raises an error so its Job Queue Entry also goes into Error++
    //If any earlier job in the chain is due but has not finished yet (Waiting / In Process / Ready and overdue),
    //the later job is also stopped, so the chain runs in Chain Sequence No. order++
    //Check is done for every Codeunit and Report job in the OnBeforeRun subscriber of "Job Queue Start Codeunit", no code needed in the job itself++
    //When a chain job finishes successfully, the later jobs which went into Error because of the chain are restarted++
    //When a chain job finishes successfully, the next Waiting job in the chain is started if it is overdue (never before its time)++
    //Jobs On Hold are skipped and never block the later jobs in the chain++

    var
        ChainTagTok: Label '[Job Queue Chain]', Locked = true;
        EarlierJobInErrorMsg: Label 'Earlier job "%1" in Job Queue Category %2 is in Error.', Comment = '%1 = Job Queue Entry Description, %2 = Job Queue Category Code';
        EarlierJobLastRunFailedMsg: Label 'Last run of earlier job "%1" in Job Queue Category %2 failed.', Comment = '%1 = Job Queue Entry Description, %2 = Job Queue Category Code';
        EarlierJobPendingMsg: Label 'Earlier job "%1" (Chain Sequence No. %2) in Job Queue Category %3 has not finished yet.', Comment = '%1 = Job Queue Entry Description, %2 = Chain Sequence No., %3 = Job Queue Category Code';
        ChainStoppedErr: Label '%1 This job was not executed. It will be restarted automatically when the earlier job finishes successfully.', Comment = '%1 = Reason';

    procedure StopIfEarlierJobFailed(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_Reason: Text;
        L_NoJobToIgnore: Guid;
    begin
        if EarlierJobFailed(_JobQueueEntry, L_Reason) then
            Error('%1 %2', ChainTagTok, StrSubstNo(ChainStoppedErr, L_Reason));

        //NEW: do not jump ahead of an earlier job that is due but not finished++
        if EarlierJobPending(_JobQueueEntry, L_Reason, L_NoJobToIgnore) then
            Error('%1 %2', ChainTagTok, StrSubstNo(ChainStoppedErr, L_Reason));
    end;

    procedure EarlierJobFailed(_JobQueueEntry: Record "Job Queue Entry"; var _Reason: Text): Boolean
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_EarlierJobQueueEntry: Record "Job Queue Entry";
    begin
        Clear(_Reason);

        if not L_CurrentJobQueueEntry.Get(_JobQueueEntry.ID) then
            exit(false);

        if L_CurrentJobQueueEntry."Job Queue Category Code" = '' then
            exit(false);

        if L_CurrentJobQueueEntry."Chain Sequence No." <= 1 then
            exit(false);

        //Check the nearest earlier job which is not On Hold. A job On Hold is skipped and does not block the later jobs++
        L_EarlierJobQueueEntry.Reset();
        L_EarlierJobQueueEntry.SetCurrentKey("Chain Sequence No.");
        L_EarlierJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_EarlierJobQueueEntry.SetRange("Chain Sequence No.", 1, L_CurrentJobQueueEntry."Chain Sequence No." - 1);
        L_EarlierJobQueueEntry.SetFilter(Status, '<>%1&<>%2', L_EarlierJobQueueEntry.Status::"On Hold",
            L_EarlierJobQueueEntry.Status::"On Hold with Inactivity Timeout");
        if L_EarlierJobQueueEntry.FindLast() then
            if JobFailed(L_EarlierJobQueueEntry, _Reason) then
                exit(true);

        exit(false);
    end;

    //NEW: earlier job in the chain is due but has not completed yet++
    procedure EarlierJobPending(_JobQueueEntry: Record "Job Queue Entry"; var _Reason: Text; _IgnoreJobID: Guid): Boolean
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_EarlierJobQueueEntry: Record "Job Queue Entry";
    begin
        Clear(_Reason);

        if not L_CurrentJobQueueEntry.Get(_JobQueueEntry.ID) then
            exit(false);

        if L_CurrentJobQueueEntry."Job Queue Category Code" = '' then
            exit(false);

        if L_CurrentJobQueueEntry."Chain Sequence No." <= 1 then
            exit(false);

        L_EarlierJobQueueEntry.Reset();
        L_EarlierJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_EarlierJobQueueEntry.SetRange("Chain Sequence No.", 1, L_CurrentJobQueueEntry."Chain Sequence No." - 1);
        if L_EarlierJobQueueEntry.FindSet() then
            repeat
                if L_EarlierJobQueueEntry.ID <> _IgnoreJobID then
                    if JobPending(L_EarlierJobQueueEntry, L_CurrentJobQueueEntry."Earliest Start Date/Time") then begin
                        _Reason := StrSubstNo(EarlierJobPendingMsg, L_EarlierJobQueueEntry.Description,
                            L_EarlierJobQueueEntry."Chain Sequence No.", L_EarlierJobQueueEntry."Job Queue Category Code");
                        exit(true);
                    end;
            until L_EarlierJobQueueEntry.Next() = 0;

        exit(false);
    end;

    local procedure JobPending(_EarlierJobQueueEntry: Record "Job Queue Entry"; _CurrentStartDateTime: DateTime): Boolean
    begin
        case _EarlierJobQueueEntry.Status of
            _EarlierJobQueueEntry.Status::Waiting,
            _EarlierJobQueueEntry.Status::"In Process":
                exit(true);
            _EarlierJobQueueEntry.Status::Ready:
                //Due at or before this job but not run yet. A recurring job that already ran today
                //has been rescheduled to its next run, so it is not caught here++
                exit(_EarlierJobQueueEntry."Earliest Start Date/Time" <= _CurrentStartDateTime);
        end;
        //On Hold / On Hold with Inactivity Timeout / Finished / Error are not pending.
        //A job On Hold is skipped, so the later jobs are not blocked by it++
        exit(false);
    end;

    local procedure JobFailed(_JobQueueEntry: Record "Job Queue Entry"; var _Reason: Text): Boolean
    var
        L_JobQueueLogEntry: Record "Job Queue Log Entry";
    begin
        if _JobQueueEntry.Status = _JobQueueEntry.Status::Error then begin
            _Reason := StrSubstNo(EarlierJobInErrorMsg, _JobQueueEntry.Description, _JobQueueEntry."Job Queue Category Code");
            exit(true);
        end;

        L_JobQueueLogEntry.Reset();
        L_JobQueueLogEntry.SetRange(ID, _JobQueueEntry.ID);
        if L_JobQueueLogEntry.FindLast() then
            if L_JobQueueLogEntry.Status = L_JobQueueLogEntry.Status::Error then begin
                _Reason := StrSubstNo(EarlierJobLastRunFailedMsg, _JobQueueEntry.Description, _JobQueueEntry."Job Queue Category Code");
                exit(true);
            end;

        exit(false);
    end;

    local procedure RestartLaterJobsStoppedByChain(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_LaterJobQueueEntry: Record "Job Queue Entry";
        L_RestartJobQueueEntry: Record "Job Queue Entry";
        L_Reason: Text;
    begin
        if not L_CurrentJobQueueEntry.Get(_JobQueueEntry.ID) then
            exit;

        if (L_CurrentJobQueueEntry."Job Queue Category Code" = '') or (L_CurrentJobQueueEntry."Chain Sequence No." <= 0) then
            exit;

        L_LaterJobQueueEntry.Reset();
        L_LaterJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_LaterJobQueueEntry.SetFilter("Chain Sequence No.", '>%1', L_CurrentJobQueueEntry."Chain Sequence No.");
        L_LaterJobQueueEntry.SetRange(Status, L_LaterJobQueueEntry.Status::Error);
        if L_LaterJobQueueEntry.FindSet() then
            repeat
                if StrPos(L_LaterJobQueueEntry."Error Message", ChainTagTok) = 1 then
                    //Restart only when no earlier job has failed AND none is still pending.
                    //The job that just finished may still show In Process here, so it is ignored++
                    if not EarlierJobFailed(L_LaterJobQueueEntry, L_Reason) then
                        if not EarlierJobPending(L_LaterJobQueueEntry, L_Reason, L_CurrentJobQueueEntry.ID) then
                            if L_RestartJobQueueEntry.Get(L_LaterJobQueueEntry.ID) then
                                L_RestartJobQueueEntry.SetStatus(L_RestartJobQueueEntry.Status::Ready);
            until L_LaterJobQueueEntry.Next() = 0;
    end;

    //After a chain job finishes, start the next job in Chain Sequence No. order, but only if it is
    //Waiting and its Earliest Start Date/Time has already passed (overdue). A job not yet due is left alone.
    //Jobs On Hold are skipped, so the job after them is picked instead++
    local procedure ActivateNextChainJob(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_NextJobQueueEntry: Record "Job Queue Entry";
        L_Reason: Text;
    begin
        if not L_CurrentJobQueueEntry.Get(_JobQueueEntry.ID) then
            exit;

        if (L_CurrentJobQueueEntry."Job Queue Category Code" = '') or (L_CurrentJobQueueEntry."Chain Sequence No." <= 0) then
            exit;

        L_NextJobQueueEntry.Reset();
        L_NextJobQueueEntry.SetCurrentKey("Chain Sequence No.");
        L_NextJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_NextJobQueueEntry.SetFilter("Chain Sequence No.", '>%1', L_CurrentJobQueueEntry."Chain Sequence No.");
        L_NextJobQueueEntry.SetFilter(Status, '<>%1&<>%2', L_NextJobQueueEntry.Status::"On Hold",
            L_NextJobQueueEntry.Status::"On Hold with Inactivity Timeout");
        if not L_NextJobQueueEntry.FindFirst() then
            exit;

        //Ready / In Process / Error are handled by standard Job Queue or by RestartLaterJobsStoppedByChain++
        if L_NextJobQueueEntry.Status <> L_NextJobQueueEntry.Status::Waiting then
            exit;

        //Not due yet, do not run it early++
        if L_NextJobQueueEntry."Earliest Start Date/Time" > CurrentDateTime then
            exit;

        //Same checks the job will do in OnBeforeRun. The job that just finished may still show In Process, so it is ignored++
        if EarlierJobFailed(L_NextJobQueueEntry, L_Reason) then
            exit;
        if EarlierJobPending(L_NextJobQueueEntry, L_Reason, L_CurrentJobQueueEntry.ID) then
            exit;

        L_NextJobQueueEntry.SetStatus(L_NextJobQueueEntry.Status::Ready);
    end;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Job Queue Start Codeunit", 'OnBeforeRun', '', false, false)]
    local procedure OnBeforeRunStopIfEarlierJobFailed(var JobQueueEntry: Record "Job Queue Entry")
    begin
        StopIfEarlierJobFailed(JobQueueEntry);
    end;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Job Queue Dispatcher", 'OnAfterSuccessExecuteJob', '', false, false)]
    local procedure OnAfterSuccessExecuteJobRestartLaterJobs(var JobQueueEntry: Record "Job Queue Entry")
    begin
        RestartLaterJobsStoppedByChain(JobQueueEntry);
        ActivateNextChainJob(JobQueueEntry);
    end;
}

