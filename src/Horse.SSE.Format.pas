unit Horse.SSE.Format;

{$IF DEFINED(FPC)}{$MODE DELPHI}{$H+}{$ENDIF}

// =============================================================================
//  horse-sse -- SSE frame formatting
//  -----------------------------------------------------------------------------
//  Pure functions; no Horse dependency. Produces UTF-8 TBytes ready to pass
//  to IHorseStreamWriter.Write(TBytes).
//
//  Dual-compile: Delphi 10.4+ (string = UnicodeString, TEncoding.UTF8) and
//  FPC 3.2.2+ (string = AnsiString, treated as already-UTF-8 by convention).
//
//  Line endings: LF only (SSE spec allows CRLF but LF is simpler and works
//  everywhere). No CRLF emitted.
// =============================================================================

interface

uses
{$IF DEFINED(FPC)}
  SysUtils,
  Classes;
{$ELSE}
  System.SysUtils,
  System.Classes;
{$IFEND}

type
  EHorseSSEInvalidField = class(Exception);

  TSSEEvent = record
    Event:  string;   // event type; empty = omit the event: field
    Data:   string;   // may contain CR, LF, CRLF (each newline starts a new data: line)
    Id:     string;   // last-event-ID; empty = omit; must not contain CR, LF or NUL
    Retry:  Integer;  // reconnect delay (ms); < 0 = omit the retry: field
    class function Default: TSSEEvent; static;
  end;

// Formats one complete SSE event block ending with a blank line.
// Raises EHorseSSEInvalidField if Event contains CR or LF, or if Id
// contains CR, LF or NUL.
function SSEFormatEvent(const AEvent: TSSEEvent): TBytes;

// Formats one or more SSE comment lines (': <text>\n' per line of AText).
// No trailing blank line; does not dispatch an event.
function SSEFormatComment(const AText: string): TBytes;

// Formats 'retry: N\n\n' — sets the client reconnect delay without
// dispatching a data event (no data: field emitted).
function SSEFormatRetry(const AMs: Integer): TBytes;

implementation

const
  FLD_EVENT:   AnsiString = 'event: ';
  FLD_ID:      AnsiString = 'id: ';
  FLD_RETRY:   AnsiString = 'retry: ';
  FLD_DATA:    AnsiString = 'data: ';
  FLD_COMMENT: AnsiString = ': ';
  LF_STR:      AnsiString = #10;

class function TSSEEvent.Default: TSSEEvent;
begin
  Result.Event := '';
  Result.Data  := '';
  Result.Id    := '';
  Result.Retry := -1;
end;

procedure WriteRaw(AStream: TMemoryStream; const AText: AnsiString);
begin
  if Length(AText) > 0 then
    AStream.WriteBuffer(AText[1], Length(AText));
end;

procedure WriteUTF8(AStream: TMemoryStream; const AText: string);
{$IF NOT DEFINED(FPC)}
var
  LBytes: TBytes;
{$IFEND}
begin
  if AText = '' then Exit;
{$IF DEFINED(FPC)}
  AStream.WriteBuffer(AText[1], Length(AText));
{$ELSE}
  LBytes := TEncoding.UTF8.GetBytes(AText);
  if Length(LBytes) > 0 then
    AStream.WriteBuffer(LBytes[0], Length(LBytes));
{$IFEND}
end;

function HasNewlineChar(const S: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to Length(S) do
    if (S[I] = #13) or (S[I] = #10) then
    begin
      Result := True;
      Exit;
    end;
end;

function HasNULChar(const S: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to Length(S) do
    if S[I] = #0 then
    begin
      Result := True;
      Exit;
    end;
end;

procedure SplitLines(const AText: string; ALines: TStringList);
var
  I, LStart, LLen: Integer;
begin
  ALines.Clear;
  if AText = '' then
  begin
    ALines.Add('');
    Exit;
  end;
  LLen   := Length(AText);
  LStart := 1;
  I      := 1;
  while I <= LLen do
  begin
    if AText[I] = #13 then
    begin
      ALines.Add(Copy(AText, LStart, I - LStart));
      if (I < LLen) and (AText[I + 1] = #10) then
        Inc(I);
      LStart := I + 1;
    end
    else if AText[I] = #10 then
    begin
      ALines.Add(Copy(AText, LStart, I - LStart));
      LStart := I + 1;
    end;
    Inc(I);
  end;
  ALines.Add(Copy(AText, LStart, LLen - LStart + 1));
end;

function StreamToBytes(AStream: TMemoryStream): TBytes;
begin
  Result := nil;
  SetLength(Result, AStream.Size);
  if AStream.Size > 0 then
  begin
    AStream.Position := 0;
    AStream.ReadBuffer(Result[0], AStream.Size);
  end;
end;

function SSEFormatEvent(const AEvent: TSSEEvent): TBytes;
var
  LStream: TMemoryStream;
  LLines:  TStringList;
  LRetry:  AnsiString;
  I:       Integer;
begin
  if HasNewlineChar(AEvent.Event) then
    raise EHorseSSEInvalidField.CreateFmt(
      'SSE field ''event'' must not contain CR or LF (got: %s)', [AEvent.Event]);
  if HasNewlineChar(AEvent.Id) or HasNULChar(AEvent.Id) then
    raise EHorseSSEInvalidField.CreateFmt(
      'SSE field ''id'' must not contain CR, LF or NUL (got: %s)', [AEvent.Id]);

  LStream := TMemoryStream.Create;
  LLines  := TStringList.Create;
  try
    // event: field (omitted when empty)
    if AEvent.Event <> '' then
    begin
      WriteRaw(LStream, FLD_EVENT);
      WriteUTF8(LStream, AEvent.Event);
      WriteRaw(LStream, LF_STR);
    end;

    // id: field (omitted when empty)
    if AEvent.Id <> '' then
    begin
      WriteRaw(LStream, FLD_ID);
      WriteUTF8(LStream, AEvent.Id);
      WriteRaw(LStream, LF_STR);
    end;

    // retry: field (omitted when < 0)
    if AEvent.Retry >= 0 then
    begin
      LRetry := AnsiString(IntToStr(AEvent.Retry));
      WriteRaw(LStream, FLD_RETRY);
      WriteRaw(LStream, LRetry);
      WriteRaw(LStream, LF_STR);
    end;

    // data: lines — always at least one, even for empty Data
    SplitLines(AEvent.Data, LLines);
    for I := 0 to LLines.Count - 1 do
    begin
      WriteRaw(LStream, FLD_DATA);
      WriteUTF8(LStream, LLines[I]);
      WriteRaw(LStream, LF_STR);
    end;

    // blank line terminates the event
    WriteRaw(LStream, LF_STR);

    Result := StreamToBytes(LStream);
  finally
    LLines.Free;
    LStream.Free;
  end;
end;

function SSEFormatComment(const AText: string): TBytes;
var
  LStream: TMemoryStream;
  LLines:  TStringList;
  I:       Integer;
begin
  LStream := TMemoryStream.Create;
  LLines  := TStringList.Create;
  try
    SplitLines(AText, LLines);
    for I := 0 to LLines.Count - 1 do
    begin
      WriteRaw(LStream, FLD_COMMENT);
      WriteUTF8(LStream, LLines[I]);
      WriteRaw(LStream, LF_STR);
    end;
    Result := StreamToBytes(LStream);
  finally
    LLines.Free;
    LStream.Free;
  end;
end;

function SSEFormatRetry(const AMs: Integer): TBytes;
var
  LStream: TMemoryStream;
  LRetry:  AnsiString;
begin
  LStream := TMemoryStream.Create;
  try
    LRetry := AnsiString(IntToStr(AMs));
    WriteRaw(LStream, FLD_RETRY);
    WriteRaw(LStream, LRetry);
    WriteRaw(LStream, LF_STR);
    WriteRaw(LStream, LF_STR);
    Result := StreamToBytes(LStream);
  finally
    LStream.Free;
  end;
end;

end.
