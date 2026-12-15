codeunit 90050 "Job Queue Chain Mgt."
{
    //Job Queue chain within the same Job Queue Category++
    //Order of the chain is maintained in "Chain Sequence No." on Job Queue Entry (0 = Not part of the chain)
    //
    //1. ORDER GATE (Job Queue Dispatcher - OnBeforeWaitForOthersWithSameCategory)
    //   Runs before the job starts, while the Job Queue Category is locked.
    //   If an earlier job in the chain is due but has not finished (Waiting / In Process / Ready and overdue),
    //   the job is put back to Waiting by the standard dispatcher (no Error), and the earlier job is woken up.
    //   This is needed because standard BC wakes the next Waiting job by "Priority Within Category" + "Entry No.",
    //   NOT by Chain Sequence No., so without this gate a later job can run before an earlier one++
    //
    //2. NEXT JOB (Job Queue Dispatcher - OnAfterSuccessHandleRequest)
    //   When a chain job finishes successfully, the next Waiting job in Chain Sequence No. order is woken up,
    //   only if it is overdue (never before its time)++
    //
    //3. FAILURE CHECK (Job Queue Start Codeunit - OnBeforeRun)
    //   If the nearest earlier job (not On Hold) is in Error or its last run failed, the job raises an error so its
    //   Job Queue Entry also goes into Error. A pending check is kept here as a safety net for timing races++
    //   When a chain job finishes successfully, the later jobs which went into Error because of the chain are restarted++
    //
    //Jobs On Hold are skipped and never block the later jobs in the chain++

    Permissions = tabledata "Job Queue Entry" = rm,
                  tabledata "Job Queue Category" = r;

    var
        ChainTagTok: Label '[Job Queue Chain]', Locked = true;
        EarlierJobInErrorMsg: Label 'Earlier job "%1" in Job Queue Category %2 is in Error.', Comment = '%1 = Job Queue Entry Description, %2 = Job Queue Category Code';
        EarlierJobLastRunFailedMsg: Label 'Last run of earlier job "%1" in Job Queue Category %2 failed.', Comment = '%1 = Job Queue Entry Description, %2 = Job Queue Category Code';
        EarlierJobPendingMsg: Label 'Earlier job "%1" (Chain Sequence No. %2) in Job Queue Category %3 has not finished yet.', Comment = '%1 = Job Queue Entry Description, %2 = Chain Sequence No., %3 = Job Queue Category Code';
        ChainStoppedErr: Label '%1 This job was not executed. It will be restarted automatically when the earlier job finishes successfully.', Comment = '%1 = Reason';

    procedure StopIfEarlierJobFailed(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_PendingJobQueueEntry: Record "Job Queue Entry";
        L_Reason: Text;
        L_NoJobToIgnore: Guid;
    begin
        if EarlierJobFailed(_JobQueueEntry, L_Reason) then
            Error('%1 %2', ChainTagTok, StrSubstNo(ChainStoppedErr, L_Reason));

        //Safety net only. The order gate normally holds the job back before it gets here++
        if FindPendingEarlierJob(_JobQueueEntry, L_NoJobToIgnore, L_PendingJobQueueEntry) then
            Error('%1 %2', ChainTagTok, StrSubstNo(ChainStoppedErr, PendingReason(L_PendingJobQueueEntry)));
    end;

    procedure EarlierJobFailed(_JobQueueEntry: Record "Job Queue Entry"; var _Reason: Text): Boolean
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_EarlierJobQueueEntry: Record "Job Queue Entry";
    begin
        Clear(_Reason);

        if not GetChainJob(_JobQueueEntry.ID, L_CurrentJobQueueEntry) then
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

    procedure EarlierJobPending(_JobQueueEntry: Record "Job Queue Entry"; var _Reason: Text; _IgnoreJobID: Guid): Boolean
    var
        L_PendingJobQueueEntry: Record "Job Queue Entry";
    begin
        Clear(_Reason);
        if not FindPendingEarlierJob(_JobQueueEntry, _IgnoreJobID, L_PendingJobQueueEntry) then
            exit(false);

        _Reason := PendingReason(L_PendingJobQueueEntry);
        exit(true);
    end;

    //Returns the lowest earlier job in the chain which is due but has not finished yet++
    local procedure FindPendingEarlierJob(_JobQueueEntry: Record "Job Queue Entry"; _IgnoreJobID: Guid; var _PendingJobQueueEntry: Record "Job Queue Entry"): Boolean
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_EarlierJobQueueEntry: Record "Job Queue Entry";
    begin
        if not GetChainJob(_JobQueueEntry.ID, L_CurrentJobQueueEntry) then
            exit(false);

        if L_CurrentJobQueueEntry."Chain Sequence No." <= 1 then
            exit(false);

        L_EarlierJobQueueEntry.Reset();
        L_EarlierJobQueueEntry.ReadIsolation(IsolationLevel::ReadCommitted);
        L_EarlierJobQueueEntry.SetCurrentKey("Chain Sequence No.");
        L_EarlierJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_EarlierJobQueueEntry.SetRange("Chain Sequence No.", 1, L_CurrentJobQueueEntry."Chain Sequence No." - 1);
        L_EarlierJobQueueEntry.SetFilter(ID, '<>%1', L_CurrentJobQueueEntry.ID);
        L_EarlierJobQueueEntry.SetAutoCalcFields(Scheduled);
        if L_EarlierJobQueueEntry.FindSet() then
            repeat
                if L_EarlierJobQueueEntry.ID <> _IgnoreJobID then
                    if JobPending(L_EarlierJobQueueEntry) then begin
                        _PendingJobQueueEntry := L_EarlierJobQueueEntry;
                        exit(true);
                    end;
            until L_EarlierJobQueueEntry.Next() = 0;

        exit(false);
    end;

    local procedure JobPending(_EarlierJobQueueEntry: Record "Job Queue Entry"): Boolean
    begin
        case _EarlierJobQueueEntry.Status of
            _EarlierJobQueueEntry.Status::Waiting:
                //Waiting only happens after the job was due, so it always has to run first++
                exit(true);
            _EarlierJobQueueEntry.Status::"In Process":
                //Same rule as standard: only a job with a live task is really running.
                //A stale In Process entry (session died) is cleaned up by standard and must not block the chain forever++
                exit(_EarlierJobQueueEntry.Scheduled);
            _EarlierJobQueueEntry.Status::Ready:
                //Due now or overdue, but not run yet. Compared with the current time (not with this job's start time),
                //because standard can reset Earliest Start Date/Time when it wakes jobs up.
                //A recurring job that already ran today has been rescheduled to its next run, so it is not caught here++
                exit(_EarlierJobQueueEntry."Earliest Start Date/Time" <= CurrentDateTime());
        end;
        //On Hold / On Hold with Inactivity Timeout / Finished / Error are not pending.
        //Error is handled by EarlierJobFailed. A job On Hold is skipped, so the later jobs are not blocked by it++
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

    local procedure PendingReason(_PendingJobQueueEntry: Record "Job Queue Entry"): Text
    begin
        exit(StrSubstNo(EarlierJobPendingMsg, _PendingJobQueueEntry.Description,
            _PendingJobQueueEntry."Chain Sequence No.", _PendingJobQueueEntry."Job Queue Category Code"));
    end;

    local procedure GetChainJob(_ID: Guid; var _JobQueueEntry: Record "Job Queue Entry"): Boolean
    begin
        if not _JobQueueEntry.Get(_ID) then
            exit(false);
        exit((_JobQueueEntry."Job Queue Category Code" <> '') and (_JobQueueEntry."Chain Sequence No." > 0));
    end;

    local procedure OtherJobInProcess(_CategoryCode: Code[10]; _ExceptJobID: Guid): Boolean
    var
        L_JobQueueEntry: Record "Job Queue Entry";
    begin
        L_JobQueueEntry.ReadIsolation(IsolationLevel::ReadCommitted);
        L_JobQueueEntry.SetRange("Job Queue Category Code", _CategoryCode);
        L_JobQueueEntry.SetRange(Status, L_JobQueueEntry.Status::"In Process");
        L_JobQueueEntry.SetFilter(ID, '<>%1', _ExceptJobID);
        exit(not L_JobQueueEntry.IsEmpty());
    end;

    //Makes sure an earlier job which blocks the chain will actually run, otherwise the chain would wait forever++
    local procedure WakeUpJob(_JobQueueEntry: Record "Job Queue Entry"; _ExceptJobID: Guid)
    var
        L_WakeJobQueueEntry: Record "Job Queue Entry";
    begin
        //Read WITHOUT lock first. A Ready job with a live task may be starting right now in its own session,
        //which locks its own record and then the category (reverse order of the gate) -> deadlock risk.
        //The record is locked only when it must be changed, and in those cases its dispatcher cannot be running++
        L_WakeJobQueueEntry.ReadIsolation(IsolationLevel::ReadCommitted);
        if not L_WakeJobQueueEntry.Get(_JobQueueEntry.ID) then
            exit;

        case L_WakeJobQueueEntry.Status of
            L_WakeJobQueueEntry.Status::Waiting:
                begin
                    //Another job of the category is running: when it finishes, the gate/next-job logic runs again++
                    if OtherJobInProcess(L_WakeJobQueueEntry."Job Queue Category Code", _ExceptJobID) then
                        exit;

                    //Waiting = its task is paused, so its dispatcher is not running and the lock is safe++
                    if not LockIfStatusUnchanged(L_WakeJobQueueEntry, L_WakeJobQueueEntry.Status::Waiting) then
                        exit;

                    //Same as standard ActivateNextJobInCategory, but for the job chosen by Chain Sequence No.++
                    if TaskScheduler.TaskExists(L_WakeJobQueueEntry."System Task ID") then begin
                        L_WakeJobQueueEntry.Status := L_WakeJobQueueEntry.Status::Ready;
                        L_WakeJobQueueEntry.Modify();
                        TaskScheduler.SetTaskReady(L_WakeJobQueueEntry."System Task ID");
                    end else
                        L_WakeJobQueueEntry.Restart(); //Task lost: create a new one++
                end;
            L_WakeJobQueueEntry.Status::Ready:
                //Ready with a live task runs by itself, nothing to do (and no lock taken).
                //Due but its task is lost: it would never run by itself, and with no task no dispatcher is running++
                if not TaskScheduler.TaskExists(L_WakeJobQueueEntry."System Task ID") then
                    if LockIfStatusUnchanged(L_WakeJobQueueEntry, L_WakeJobQueueEntry.Status::Ready) then
                        if not TaskScheduler.TaskExists(L_WakeJobQueueEntry."System Task ID") then
                            L_WakeJobQueueEntry.Restart();
        end;
    end;

    local procedure LockIfStatusUnchanged(var _JobQueueEntry: Record "Job Queue Entry"; _ExpectedStatus: Option): Boolean
    begin
        _JobQueueEntry.ReadIsolation(IsolationLevel::UpdLock);
        if not _JobQueueEntry.Get(_JobQueueEntry.ID) then
            exit(false);
        exit(_JobQueueEntry.Status = _ExpectedStatus);
    end;

    local procedure RestartLaterJobsStoppedByChain(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_LaterJobQueueEntry: Record "Job Queue Entry";
        L_RestartJobQueueEntry: Record "Job Queue Entry";
        L_Reason: Text;
    begin
        //Use the record passed in: a non-recurring job is already deleted by standard at this point++
        L_CurrentJobQueueEntry := _JobQueueEntry;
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
                    //The job that just finished is ignored++
                    if not EarlierJobFailed(L_LaterJobQueueEntry, L_Reason) then
                        if not EarlierJobPending(L_LaterJobQueueEntry, L_Reason, L_CurrentJobQueueEntry.ID) then
                            if L_RestartJobQueueEntry.Get(L_LaterJobQueueEntry.ID) then
                                L_RestartJobQueueEntry.SetStatus(L_RestartJobQueueEntry.Status::Ready);
            until L_LaterJobQueueEntry.Next() = 0;
    end;

    //After a chain job finishes, wake up the next Waiting job in Chain Sequence No. order, but only if it is
    //overdue. A job not yet due is left alone. Jobs On Hold are skipped++
    local procedure ActivateNextChainJob(_JobQueueEntry: Record "Job Queue Entry")
    var
        L_CurrentJobQueueEntry: Record "Job Queue Entry";
        L_NextJobQueueEntry: Record "Job Queue Entry";
        L_Reason: Text;
    begin
        //Use the record passed in: a non-recurring job is already deleted by standard at this point++
        L_CurrentJobQueueEntry := _JobQueueEntry;
        if (L_CurrentJobQueueEntry."Job Queue Category Code" = '') or (L_CurrentJobQueueEntry."Chain Sequence No." <= 0) then
            exit;

        L_NextJobQueueEntry.Reset();
        L_NextJobQueueEntry.ReadIsolation(IsolationLevel::ReadCommitted);
        L_NextJobQueueEntry.SetCurrentKey("Chain Sequence No.");
        L_NextJobQueueEntry.SetRange("Job Queue Category Code", L_CurrentJobQueueEntry."Job Queue Category Code");
        L_NextJobQueueEntry.SetFilter("Chain Sequence No.", '>%1', L_CurrentJobQueueEntry."Chain Sequence No.");
        L_NextJobQueueEntry.SetRange(Status, L_NextJobQueueEntry.Status::Waiting);
        L_NextJobQueueEntry.SetFilter("Earliest Start Date/Time", '<=%1', CurrentDateTime()); //Overdue only, never before its time++
        if not L_NextJobQueueEntry.FindFirst() then
            exit;

        if EarlierJobFailed(L_NextJobQueueEntry, L_Reason) then
            exit;
        if EarlierJobPending(L_NextJobQueueEntry, L_Reason, L_CurrentJobQueueEntry.ID) then
            exit;

        WakeUpJob(L_NextJobQueueEntry, L_CurrentJobQueueEntry.ID);
    end;

    //ORDER GATE: hold the job back (Waiting) while an earlier job in the chain is due but not finished++
    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Job Queue Dispatcher", 'OnBeforeWaitForOthersWithSameCategory', '', false, false)]
    local procedure OnBeforeWaitForOthersHoldBackUntilEarlierJobDone(var CurrJobQueueEntry: Record "Job Queue Entry"; var Result: Boolean; var IsHandled: Boolean)
    var
        L_JobQueueCategory: Record "Job Queue Category";
        L_PendingJobQueueEntry: Record "Job Queue Entry";
        L_NoJobToIgnore: Guid;
    begin
        if IsHandled then
            exit;

        if (CurrJobQueueEntry."Job Queue Category Code" = '') or (CurrJobQueueEntry."Chain Sequence No." <= 1) then
            exit;

        //Same semaphore as standard, so two jobs of the category do not pass the gate at the same time++
        L_JobQueueCategory.ReadIsolation(IsolationLevel::UpdLock);
        if not L_JobQueueCategory.Get(CurrJobQueueEntry."Job Queue Category Code") then
            exit;

        if not FindPendingEarlierJob(CurrJobQueueEntry, L_NoJobToIgnore, L_PendingJobQueueEntry) then
            exit; //Chain is fine, standard decides as usual++

        //Standard dispatcher now puts this job in Waiting (no Error, no run)++
        Result := true;
        IsHandled := true;

        //Make sure the earlier job runs, so this job is woken up again after it++
        WakeUpJob(L_PendingJobQueueEntry, CurrJobQueueEntry.ID);
    end;

    //FAILURE CHECK + safety net++
    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Job Queue Start Codeunit", 'OnBeforeRun', '', false, false)]
    local procedure OnBeforeRunStopIfEarlierJobFailed(var JobQueueEntry: Record "Job Queue Entry")
    begin
        StopIfEarlierJobFailed(JobQueueEntry);
    end;

    //NEXT JOB: runs after the job status is updated (no longer In Process), before standard wakes its own next job++
    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Job Queue Dispatcher", 'OnAfterSuccessHandleRequest', '', false, false)]
    local procedure OnAfterSuccessHandleRequestRunNextChainJob(var JobQueueEntry: Record "Job Queue Entry")
    begin
        RestartLaterJobsStoppedByChain(JobQueueEntry);
        ActivateNextChainJob(JobQueueEntry);
    end;
}