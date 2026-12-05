program SSEDemoFPH;

{$APPTYPE CONSOLE}
{$IF DEFINED(FPC)}{$MODE DELPHI}{$H+}{$ENDIF}

(*
  Minimal fphttpserver demo server for the live curl gate (live-curl-fphttpserver.sh).
  Compile with FPC -- fphttpserver is the default Horse provider on FPC when no
  HORSE_PROVIDER_* define is set.
  Destination: horse-sse/tests/SSEDemoFPH.lpr
  Port: PORT env var (default 19102). Sends 10 events at 500 ms intervals.
  FPC / Linux only -- fphttpserver is the default FPC transport (single-threaded).
*)

uses
{$IF DEFINED(FPC)}
  {$IF DEFINED(UNIX)}cthreads,{$ENDIF}
  SysUtils,
  Classes,
{$ELSE}
  System.SysUtils,
  System.Classes,
{$IFEND}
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
      Writeln(StdErr, '[SSEDemoFPH] ' + E.ClassName + ': ' + E.Message);
      Flush(StdErr);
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
  LPort := StrToIntDef(GetEnvironmentVariable('PORT'), 19102);
  THorse.Get('/ping', HandlePing);
  THorse.Get('/events', HandleEvents);
  Writeln('horse-sse fphttpserver demo listening on ' + IntToStr(LPort));
  Flush(Output);
  THorse.Listen(LPort);
end.
