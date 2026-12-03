program HorseSSETests;

{$APPTYPE CONSOLE}
{$IF DEFINED(FPC)}{$MODE DELPHI}{$H+}{$ENDIF}

uses
{$IF DEFINED(FPC)}
  {$IF DEFINED(UNIX)}cthreads,{$ENDIF}
  SysUtils,
  Classes,
{$ELSE}
  System.SysUtils,
  System.Classes,
{$IFEND}
  Horse.Request,
  Horse.Response,
  Horse.SSE.Format,
  Horse.SSE.Writer,
  Horse.SSE.Response;

// ---------------------------------------------------------------------------
// Test infrastructure
// ---------------------------------------------------------------------------

var
  GTotal:    Integer = 0;
  GFailures: Integer = 0;

procedure Ok(const AWhat: string);
begin
  Inc(GTotal);
  Writeln('  PASS  ', AWhat);
end;

procedure Fail(const AWhat, ADetail: string);
begin
  Inc(GTotal);
  Inc(GFailures);
  Writeln('  FAIL  ', AWhat, '  [', ADetail, ']');
end;

procedure AssertTrue(const AWhat: string; ACond: Boolean);
begin
  if ACond then Ok(AWhat) else Fail(AWhat, 'expected True');
end;

procedure AssertFalse(const AWhat: string; ACond: Boolean);
begin
  if not ACond then Ok(AWhat) else Fail(AWhat, 'expected False');
end;

procedure AssertEqualStr(const AWhat, AExpected, AActual: string);
begin
  if AExpected = AActual then Ok(AWhat)
  else Fail(AWhat, 'expected [' + AExpected + '] got [' + AActual + ']');
end;

procedure AssertEqualInt(const AWhat: string; AExpected, AActual: Int64);
begin
  if AExpected = AActual then Ok(AWhat)
  else Fail(AWhat, 'expected ' + IntToStr(AExpected) + ' got ' + IntToStr(AActual));
end;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function BytesToAnsiStr(const B: TBytes): AnsiString;
var
  I: Integer;
begin
  SetLength(Result, Length(B));
  for I := 0 to Length(B) - 1 do
    Result[I + 1] := AnsiChar(B[I]);
end;

function BytesContainsSeq(const AData: TBytes;
                           const ASeq: array of Byte): Boolean;
var
  I, J: Integer;
  LMatch: Boolean;
begin
  Result := False;
  if Length(ASeq) = 0 then
  begin
    Result := True;
    Exit;
  end;
  for I := 0 to Length(AData) - Length(ASeq) do
  begin
    LMatch := True;
    for J := 0 to High(ASeq) do
      if AData[I + J] <> ASeq[J] then
      begin
        LMatch := False;
        Break;
      end;
    if LMatch then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

// ---------------------------------------------------------------------------
// Fake IHorseStreamWriter
// ---------------------------------------------------------------------------

type
  // Test-only interface that extends IHorseStreamWriter with helper methods.
  // Holding LFake as ITestStreamWriter keeps it alive while the Writer holds
  // the IHorseStreamWriter reference — no double-free when LWriter.Free drops
  // the Writer's refcount and LFake := nil drops the test's refcount.
  ITestStreamWriter = interface(IHorseStreamWriter)
    ['{B4C5D6E7-F890-1234-5678-9ABCDEF01234}']
    procedure Disconnect;
    function GetBuffer: TBytes;
    procedure ClearBuffer;
  end;

  TFakeStreamWriter = class(TInterfacedObject, IHorseStreamWriter, ITestStreamWriter)
  strict private
    FBuffer:    TBytes;
    FConnected: Boolean;
    procedure AppendBytes(const ABytes: TBytes);
  public
    constructor Create(const AConnected: Boolean = True);
    procedure Write(const AText: string); overload;
    procedure Write(const ABytes: TBytes); overload;
    procedure Flush;
    procedure Close;
    function IsConnected: Boolean;
    procedure Disconnect;
    function GetBuffer: TBytes;
    procedure ClearBuffer;
  end;

constructor TFakeStreamWriter.Create(const AConnected: Boolean);
begin
  inherited Create;
  FConnected := AConnected;
  SetLength(FBuffer, 0);
end;

procedure TFakeStreamWriter.AppendBytes(const ABytes: TBytes);
var
  LOldLen, LLen: Integer;
begin
  if not FConnected then Exit;
  LLen    := Length(ABytes);
  LOldLen := Length(FBuffer);
  SetLength(FBuffer, LOldLen + LLen);
  if LLen > 0 then
    Move(ABytes[0], FBuffer[LOldLen], LLen);
end;

procedure TFakeStreamWriter.Write(const AText: string);
var
  LBytes: TBytes;
begin
{$IF DEFINED(FPC)}
  SetLength(LBytes, Length(AText));
  if Length(AText) > 0 then
    Move(AText[1], LBytes[0], Length(AText));
{$ELSE}
  LBytes := TEncoding.UTF8.GetBytes(AText);
{$IFEND}
  AppendBytes(LBytes);
end;

procedure TFakeStreamWriter.Write(const ABytes: TBytes);
begin
  AppendBytes(ABytes);
end;

procedure TFakeStreamWriter.Flush;
begin
end;

procedure TFakeStreamWriter.Close;
begin
  FConnected := False;
end;

function TFakeStreamWriter.IsConnected: Boolean;
begin
  Result := FConnected;
end;

procedure TFakeStreamWriter.Disconnect;
begin
  FConnected := False;
end;

function TFakeStreamWriter.GetBuffer: TBytes;
begin
  Result := FBuffer;
end;

procedure TFakeStreamWriter.ClearBuffer;
begin
  SetLength(FBuffer, 0);
end;

// ---------------------------------------------------------------------------
// Response header helper
// ---------------------------------------------------------------------------

function GetCustomHeader(const ARes: THorseResponse;
                          const AName: string): string;
begin
{$IF DEFINED(FPC)}
  if ARes.CustomHeaders = nil then
    Result := ''
  else
    Result := ARes.CustomHeaders.Values[AName];
{$ELSE}
  if ARes.CustomHeaders = nil then
    Result := ''
  else if not ARes.CustomHeaders.TryGetValue(AName, Result) then
    Result := '';
{$IFEND}
end;

// ---------------------------------------------------------------------------
// F01-F19 — Format tests
// ---------------------------------------------------------------------------

procedure TestFormat;
var
  LEvt:    TSSEEvent;
  LBytes:  TBytes;
  LRaised: Boolean;
begin
  Writeln;
  Writeln('-- SSE Format --');

  // F01: empty data always produces one data: line + blank
  LEvt      := TSSEEvent.Default;
  LEvt.Data := '';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F01: empty data',
    'data: '#10#10, string(BytesToAnsiStr(LBytes)));

  // F02: single-line data
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'hello';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F02: single-line data',
    'data: hello'#10#10, string(BytesToAnsiStr(LBytes)));

  // F03: multi-line data split by LF
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'line1'#10'line2';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F03: multi-line data (LF)',
    'data: line1'#10'data: line2'#10#10, string(BytesToAnsiStr(LBytes)));

  // F04: multi-line data split by CRLF
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'a'#13#10'b';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F04: multi-line data (CRLF)',
    'data: a'#10'data: b'#10#10, string(BytesToAnsiStr(LBytes)));

  // F05: multi-line data split by CR alone
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'x'#13'y';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F05: multi-line data (CR)',
    'data: x'#10'data: y'#10#10, string(BytesToAnsiStr(LBytes)));

  // F06: event field present
  LEvt       := TSSEEvent.Default;
  LEvt.Event := 'update';
  LEvt.Data  := 'msg';
  LBytes     := SSEFormatEvent(LEvt);
  AssertEqualStr('F06: event field present',
    'event: update'#10'data: msg'#10#10, string(BytesToAnsiStr(LBytes)));

  // F07: event field empty → no event: line
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'msg';
  LBytes    := SSEFormatEvent(LEvt);
  AssertFalse('F07: empty event omitted',
    Pos('event:', string(BytesToAnsiStr(LBytes))) > 0);

  // F08: id field present
  LEvt      := TSSEEvent.Default;
  LEvt.Id   := '42';
  LEvt.Data := 'msg';
  LBytes    := SSEFormatEvent(LEvt);
  AssertEqualStr('F08: id field present',
    'id: 42'#10'data: msg'#10#10, string(BytesToAnsiStr(LBytes)));

  // F09: id field empty → no id: line
  LEvt      := TSSEEvent.Default;
  LEvt.Data := 'msg';
  LBytes    := SSEFormatEvent(LEvt);
  AssertFalse('F09: empty id omitted',
    Pos('id:', string(BytesToAnsiStr(LBytes))) > 0);

  // F10: retry field when >= 0
  LEvt       := TSSEEvent.Default;
  LEvt.Retry := 3000;
  LEvt.Data  := 'x';
  LBytes     := SSEFormatEvent(LEvt);
  AssertTrue('F10: retry field present',
    Pos('retry: 3000', string(BytesToAnsiStr(LBytes))) > 0);

  // F11: retry field when < 0 → omitted
  LEvt       := TSSEEvent.Default;
  LEvt.Retry := -1;
  LEvt.Data  := 'x';
  LBytes     := SSEFormatEvent(LEvt);
  AssertFalse('F11: retry field absent when < 0',
    Pos('retry:', string(BytesToAnsiStr(LBytes))) > 0);

  // F12: all fields combined, correct order: event id retry data
  LEvt       := TSSEEvent.Default;
  LEvt.Event := 'update';
  LEvt.Id    := '7';
  LEvt.Retry := 1000;
  LEvt.Data  := 'payload';
  LBytes     := SSEFormatEvent(LEvt);
  AssertEqualStr('F12: all fields, field order',
    'event: update'#10'id: 7'#10'retry: 1000'#10'data: payload'#10#10,
    string(BytesToAnsiStr(LBytes)));

  // F13: UTF-8 multi-byte payload (euro sign U+20AC = $E2 $82 $AC)
  // Source file is UTF-8: Delphi reads '€' as U+20AC (UnicodeString);
  // FPC reads the 3 raw UTF-8 bytes ($E2,$82,$AC) as AnsiString.
  // Both paths produce [$E2,$82,$AC] on the wire.
  LEvt      := TSSEEvent.Default;
  LEvt.Data := '€';
  LBytes    := SSEFormatEvent(LEvt);
  AssertTrue('F13: UTF-8 euro sign ($E2,$82,$AC) present in bytes',
    BytesContainsSeq(LBytes, [$E2, $82, $AC]));

  // F14: LF in event field → raises EHorseSSEInvalidField
  LEvt       := TSSEEvent.Default;
  LEvt.Event := 'bad'#10'field';
  LEvt.Data  := 'x';
  LRaised    := False;
  try
    LBytes := SSEFormatEvent(LEvt);
  except
    on E: EHorseSSEInvalidField do LRaised := True;
  end;
  AssertTrue('F14: LF in event raises EHorseSSEInvalidField', LRaised);

  // F15: CR in event field → raises EHorseSSEInvalidField
  LEvt       := TSSEEvent.Default;
  LEvt.Event := 'bad'#13'field';
  LEvt.Data  := 'x';
  LRaised    := False;
  try
    LBytes := SSEFormatEvent(LEvt);
  except
    on E: EHorseSSEInvalidField do LRaised := True;
  end;
  AssertTrue('F15: CR in event raises EHorseSSEInvalidField', LRaised);

  // F16: NUL in id field → raises EHorseSSEInvalidField
  LEvt       := TSSEEvent.Default;
  LEvt.Id    := 'bad'#0'field';
  LEvt.Data  := 'x';
  LRaised    := False;
  try
    LBytes := SSEFormatEvent(LEvt);
  except
    on E: EHorseSSEInvalidField do LRaised := True;
  end;
  AssertTrue('F16: NUL in id raises EHorseSSEInvalidField', LRaised);

  // F17: LF in id field → raises EHorseSSEInvalidField
  LEvt       := TSSEEvent.Default;
  LEvt.Id    := 'bad'#10'id';
  LEvt.Data  := 'x';
  LRaised    := False;
  try
    LBytes := SSEFormatEvent(LEvt);
  except
    on E: EHorseSSEInvalidField do LRaised := True;
  end;
  AssertTrue('F17: LF in id raises EHorseSSEInvalidField', LRaised);

  // F18: comment single line
  LBytes := SSEFormatComment('hello');
  AssertEqualStr('F18: comment single line',
    ': hello'#10, string(BytesToAnsiStr(LBytes)));

  // F19: comment multi-line (LF split)
  LBytes := SSEFormatComment('line1'#10'line2');
  AssertEqualStr('F19: comment multi-line',
    ': line1'#10': line2'#10, string(BytesToAnsiStr(LBytes)));
end;

// ---------------------------------------------------------------------------
// W01-W15 — Writer tests
// ---------------------------------------------------------------------------

procedure TestWriter;
var
  LFake:   ITestStreamWriter;
  LWriter: THorseSSEWriter;
  LResult: Boolean;
  LBuf:    AnsiString;
  LEvt:    TSSEEvent;
begin
  Writeln;
  Writeln('-- SSE Writer --');

  // W01: Send(data) produces correct bytes
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Send('hello');
    LBuf    := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W01: Send(data) returns True', LResult);
    AssertEqualStr('W01: Send(data) bytes',
      'data: hello'#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W02: Send(event, data, id) produces correct bytes
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Send('update', 'payload', '5');
    LBuf    := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W02: Send(event,data,id) returns True', LResult);
    AssertEqualStr('W02: Send(event,data,id) bytes',
      'event: update'#10'id: 5'#10'data: payload'#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W03: SendEvent with retry set
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LEvt       := TSSEEvent.Default;
    LEvt.Event := 'ev';
    LEvt.Data  := 'd';
    LEvt.Id    := '1';
    LEvt.Retry := 2000;
    LResult    := LWriter.SendEvent(LEvt);
    LBuf       := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W03: SendEvent returns True', LResult);
    AssertEqualStr('W03: SendEvent all-fields bytes',
      'event: ev'#10'id: 1'#10'retry: 2000'#10'data: d'#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W04: IsConnected = True after Create
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    AssertTrue('W04: IsConnected = True after Create', LWriter.IsConnected);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W05: Send returns False when underlying writer is disconnected
  LFake   := TFakeStreamWriter.Create(False);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Send('x');
    AssertFalse('W05: Send returns False on disconnected fake', LResult);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W06: IsConnected = False after first failed Send
  LFake   := TFakeStreamWriter.Create(False);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LWriter.Send('x');
    AssertFalse('W06: IsConnected False after failed Send', LWriter.IsConnected);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W07: Subsequent Send after disconnect returns False, adds nothing to buffer
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LWriter.Send('first');
    LFake.Disconnect;
    LWriter.Send('second');  // sets FConnected := False
    LWriter.Send('third');   // FConnected already False → no write
    // Buffer should contain only the first send
    LBuf := BytesToAnsiStr(LFake.GetBuffer);
    AssertEqualStr('W07: buffer contains only first Send',
      'data: first'#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W08: Comment writes ': text\n'
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Comment('note');
    LBuf    := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W08: Comment returns True', LResult);
    AssertEqualStr('W08: Comment bytes', ': note'#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W09: Heartbeat writes ': \n\n' (comment + blank line = 4 bytes)
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Heartbeat;
    LBuf    := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W09: Heartbeat returns True', LResult);
    AssertEqualInt('W09: Heartbeat byte count', 4, Length(LFake.GetBuffer));
    AssertEqualStr('W09: Heartbeat bytes', ': '#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W10: Retry writes 'retry: N\n\n' (no data line)
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.Retry(5000);
    LBuf    := BytesToAnsiStr(LFake.GetBuffer);
    AssertTrue('W10: Retry returns True', LResult);
    AssertEqualStr('W10: Retry bytes', 'retry: 5000'#10#10, string(LBuf));
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W11: LastEventId empty initially
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    AssertEqualStr('W11: LastEventId empty initially', '', LWriter.LastEventId);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W12: LastEventId updated after successful Send with id
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LWriter.Send('update', 'data', 'my-id');
    AssertEqualStr('W12: LastEventId updated after Send', 'my-id', LWriter.LastEventId);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W13: LastEventId not updated when Send fails
  LFake   := TFakeStreamWriter.Create(False);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LWriter.Send('update', 'data', 'my-id');
    AssertEqualStr('W13: LastEventId unchanged on failed Send', '', LWriter.LastEventId);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W14: HeartbeatIfDue(0) fires immediately (interval=0 always elapsed)
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.HeartbeatIfDue(0);
    AssertTrue('W14: HeartbeatIfDue(0) returns True', LResult);
    AssertTrue('W14: HeartbeatIfDue(0) wrote heartbeat bytes',
      Length(LFake.GetBuffer) > 0);
  finally
    LWriter.Free;
    LFake := nil;
  end;

  // W15: HeartbeatIfDue(large) does not fire immediately
  LFake   := TFakeStreamWriter.Create(True);
  LWriter := THorseSSEWriter.Create(LFake);
  try
    LResult := LWriter.HeartbeatIfDue(60000);
    AssertTrue('W15: HeartbeatIfDue(60000) returns True (connected)', LResult);
    AssertEqualInt('W15: HeartbeatIfDue(60000) wrote nothing',
      0, Length(LFake.GetBuffer));
  finally
    LWriter.Free;
    LFake := nil;
  end;
end;

// ---------------------------------------------------------------------------
// R01-R04 — Response tests (in-process, no live server)
// ---------------------------------------------------------------------------

procedure TestResponse;
var
  LRes: THorseResponse;
  LReq: THorseRequest;
begin
  Writeln;
  Writeln('-- SSE Response --');

  // R01-R03: Prepare sets the three required headers
  LRes := THorseResponse.Create(nil);
  try
    THorseSSE.Prepare(LRes);
    AssertEqualStr('R01: Prepare sets Content-Type = text/event-stream',
      'text/event-stream', LRes.CSContentType);
    AssertEqualStr('R02: Prepare sets Cache-Control: no-cache',
      'no-cache', GetCustomHeader(LRes, 'Cache-Control'));
    AssertEqualStr('R03: Prepare sets X-Accel-Buffering: no',
      'no', GetCustomHeader(LRes, 'X-Accel-Buffering'));
  finally
    LRes.Free;
  end;

  // R04: LastEventId returns '' when header absent
  LReq := THorseRequest.Create;
  try
    AssertEqualStr('R04: LastEventId returns empty when header absent',
      '', THorseSSE.LastEventId(LReq));
  finally
    LReq.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

begin
  Writeln('horse-sse conformance tests');
  TestFormat;
  TestWriter;
  TestResponse;
  Writeln;
  Writeln(Format('Passed: %d  Failed: %d  Total: %d',
    [GTotal - GFailures, GFailures, GTotal]));
  if GFailures > 0 then
    Halt(1);
end.
