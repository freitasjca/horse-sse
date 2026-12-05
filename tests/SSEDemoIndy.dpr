program SSEDemoIndy;

{$APPTYPE CONSOLE}

(*
  Minimal Indy demo server for the live curl gate (live-curl-indy.ps1).
  Compile with dcc64 -- Indy is the Horse default provider on Delphi.
  No provider define needed; do not pass HORSE_PROVIDER_* on the command line.
  Destination: horse-sse/tests/SSEDemoIndy.dpr
  Port: PORT env var (default 19101). Sends 10 events at 500 ms intervals.
  Windows / Delphi only -- Indy is not available for FPC/Linux.
*)

uses
  System.SysUtils,
  System.Classes,
  Horse,
  Horse.SSE.Writer,
  Horse.SSE.Response;

type
  TDemoSession = class(THorseSSESession)
  public
    procedure Execute(const SSE: THorseSSEWriter); override;
  end;

procedure TDemoSession.Execute(const SSE: THorseSSEWriter);
var I: Integer;
begin
  for I := 1 to 10 do
  begin
    if not SSE.Send('ping', IntToStr(I)) then Break;
    Sleep(500);
  end;
end;

procedure HandleEvents(Req: THorseRequest; Res: THorseResponse; Next: TNextProc);
var LSession: TDemoSession;
begin
  try
    LSession := TDemoSession.Create;
    try
      THorseSSE.Stream(Res, LSession);
    finally
      LSession.Free;
    end;
  except
    on E: Exception do
    begin
      Writeln(ErrOutput, '[SSEDemoIndy] ' + E.ClassName + ': ' + E.Message);
      Flush(ErrOutput);
      raise;
    end;
  end;
end;

procedure HandlePing(Req: THorseRequest; Res: THorseResponse; Next: TNextProc);
begin
  Res.ContentType('text/plain').Send('pong');
end;

var LPort: Integer;

begin
  LPort := StrToIntDef(GetEnvironmentVariable('PORT'), 19101);
  THorse.Get('/ping', HandlePing);
  THorse.Get('/events', HandleEvents);
  Writeln('horse-sse Indy demo listening on ' + IntToStr(LPort));
  Flush(Output);
  THorse.Listen(LPort);
end.
