unit Horse.SSE.Writer;

{$IF DEFINED(FPC)}{$MODE DELPHI}{$H+}{$ENDIF}

// =============================================================================
//  horse-sse -- SSE event writer
//  -----------------------------------------------------------------------------
//  THorseSSEWriter wraps an IHorseStreamWriter and formats SSE frames using
//  Horse.SSE.Format. Single-threaded by contract: the handler's own loop
//  calls Send/Heartbeat/Comment; no background thread writes to the same
//  writer concurrently.
//
//  Lifetime: one route handler invocation. Created by THorseSSE.Stream
//  before passing to THorseSSESession.Execute; freed when Execute returns.
//  Does NOT own the underlying IHorseStreamWriter (the Horse streaming
//  infrastructure manages its lifetime).
//
//  Disconnect: Send/Comment/Heartbeat check IsConnected before writing and
//  catch write exceptions. After a False return the writer is permanently
//  disconnected; subsequent calls return False immediately.
// =============================================================================

interface

uses
{$IF DEFINED(FPC)}
  SysUtils,
  Classes,
{$ELSE}
  System.SysUtils,
  System.Classes,
{$IFEND}
  Horse.Response,
  Horse.SSE.Format;

type
  THorseSSEWriter = class
  strict private
    FWriter:        IHorseStreamWriter;
    FConnected:     Boolean;
    FLastEventId:   string;
    FLastHeartbeat: LongWord;
    function DoWrite(const ABytes: TBytes): Boolean;
  public
    constructor Create(const AWriter: IHorseStreamWriter);
    destructor Destroy; override;

    // Send a data-only event. Returns False if the client has disconnected.
    function Send(const AData: string): Boolean; overload;
    // Send a full event (event type, data, optional id).
    function Send(const AEvent, AData: string;
                  const AId: string = ''): Boolean; overload;
    // Send a pre-built TSSEEvent.
    function SendEvent(const AEvent: TSSEEvent): Boolean;
    // Send a comment line (': <text>\n'). Useful as an in-band annotation.
    function Comment(const AText: string): Boolean;
    // Send a keepalive heartbeat comment followed by a blank line.
    function Heartbeat: Boolean;
    // Send a heartbeat only if at least AIntervalMs ms have passed since the
    // last heartbeat (or since the writer was created). Returns False on
    // disconnect, True otherwise (even when the interval has not elapsed).
    function HeartbeatIfDue(const AIntervalMs: Integer): Boolean;
    // Send a retry: field that sets the client's reconnect delay (ms).
    // Sends a minimal event (retry: N\n\n) that does not dispatch a data event.
    function Retry(const AMs: Integer): Boolean;

    property IsConnected: Boolean read FConnected;
    // The id sent with the last successfully delivered event that had a
    // non-empty Id field. Empty if no such event has been sent.
    property LastEventId: string  read FLastEventId;
  end;

implementation

constructor THorseSSEWriter.Create(const AWriter: IHorseStreamWriter);
begin
  inherited Create;
  FWriter        := AWriter;
  FConnected     := True;
  FLastEventId   := '';
  FLastHeartbeat := TThread.GetTickCount;
end;

destructor THorseSSEWriter.Destroy;
begin
  FWriter := nil;
  inherited;
end;

function THorseSSEWriter.DoWrite(const ABytes: TBytes): Boolean;
begin
  if not FConnected then
  begin
    Result := False;
    Exit;
  end;
  if Length(ABytes) = 0 then
  begin
    Result := True;
    Exit;
  end;
  if not FWriter.IsConnected then
  begin
    FConnected := False;
    Result     := False;
    Exit;
  end;
  try
    FWriter.Write(ABytes);
    Result := True;
  except
    FConnected := False;
    Result     := False;
  end;
end;

function THorseSSEWriter.Send(const AData: string): Boolean;
var
  LEvt: TSSEEvent;
begin
  LEvt      := TSSEEvent.Default;
  LEvt.Data := AData;
  Result    := SendEvent(LEvt);
end;

function THorseSSEWriter.Send(const AEvent, AData: string;
                               const AId: string): Boolean;
var
  LEvt: TSSEEvent;
begin
  LEvt       := TSSEEvent.Default;
  LEvt.Event := AEvent;
  LEvt.Data  := AData;
  LEvt.Id    := AId;
  Result     := SendEvent(LEvt);
end;

function THorseSSEWriter.SendEvent(const AEvent: TSSEEvent): Boolean;
var
  LBytes: TBytes;
begin
  LBytes := SSEFormatEvent(AEvent);
  Result := DoWrite(LBytes);
  if Result and (AEvent.Id <> '') then
    FLastEventId := AEvent.Id;
end;

function THorseSSEWriter.Comment(const AText: string): Boolean;
begin
  Result := DoWrite(SSEFormatComment(AText));
end;

function THorseSSEWriter.Heartbeat: Boolean;
var
  LBytes: TBytes;
begin
  // ': \n\n' = comment line followed by blank line
  LBytes := SSEFormatComment('');
  SetLength(LBytes, Length(LBytes) + 1);
  LBytes[High(LBytes)] := $0A;
  Result := DoWrite(LBytes);
  if Result then
    FLastHeartbeat := TThread.GetTickCount;
end;

function THorseSSEWriter.HeartbeatIfDue(const AIntervalMs: Integer): Boolean;
var
  LNow:     LongWord;
  LElapsed: Integer;
begin
  if not FConnected then
  begin
    Result := False;
    Exit;
  end;
  LNow     := TThread.GetTickCount;
  LElapsed := Integer(LNow - FLastHeartbeat);
  if LElapsed >= AIntervalMs then
    Result := Heartbeat
  else
    Result := True;
end;

function THorseSSEWriter.Retry(const AMs: Integer): Boolean;
begin
  Result := DoWrite(SSEFormatRetry(AMs));
end;

end.
