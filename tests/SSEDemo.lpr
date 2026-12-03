program SSEDemo;

{$APPTYPE CONSOLE}
{$IF DEFINED(FPC)}{$MODE DELPHI}{$H+}{$ENDIF}

// Minimal CrossSocket demo server for the live curl gate.
// Build with -dHORSE_PROVIDER_CROSSSOCKET and CrossSocket/CS provider in -Fu.
// Port: PORT env var (default 19099). Sends 10 events at 500 ms intervals.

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

// ---------------------------------------------------------------------------
// Session: 10 × 'ping' events, 500 ms apart
// ---------------------------------------------------------------------------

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

// ---------------------------------------------------------------------------
// Route handler (procedure of object not needed — global proc is FPC-safe)
// ---------------------------------------------------------------------------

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
      Writeln(StdErr, '[SSEDemo] ' + E.ClassName + ': ' + E.Message);
      Flush(StdErr);
      raise;
    end;
  end;
end;

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

var LPort: Integer;

begin
  LPort := StrToIntDef(GetEnvironmentVariable('PORT'), 19099);
  THorse.Get('/events', HandleEvents);
  Writeln('horse-sse demo listening on ' + IntToStr(LPort));
  Flush(Output);
  THorse.Listen(LPort);
end.
