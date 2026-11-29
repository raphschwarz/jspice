// KiCad's transmission line calculations, run by KiCad's own code, for checking the Swift port's (KiCadRouter's
// Transline.swift and TrackImpedance.swift) against: random lines of every kind analysed and synthesised
//
// - as KiCad's PCB Calculator runs them: its Transmission Lines page's classes (pcb_calculator/transline's MICROSTRIP_UI,
//   C_MICROSTRIP, STRIPLINE_UI, C_STRIPLINE, COPLANAR and GROUNDEDCOPLANAR) with this program as their dialog (the
//   fields they read, the fields and result lines they write, the fields they mark), and
// - as the Board Setup's Tuning Profiles page runs them for a track's width, a differential pair's gap or their delay
//   (pcbnew/dialogs/panel_setup_tuning_profile_info.cpp's calculateSingleMicrostrip, calculateSingleStripline,
//   calculateDifferentialMicrostrip and calculateDifferentialStripline: the page itself needs KiCad's windows, so the
//   parameters it gives the calculations are set here as it sets them, and what it reads back is read as it reads it).
//
//     kicad-transline COUNT [SEED]     COUNT cases of each kind, as JSON
//
// Every number is written as the bits of its double (16 hex digits), so that the port can be held to the last bit.
// A calculation that does not end (COUPLED_MICROSTRIP::synth_width's Newton's method has no limit to its rounds) is
// stopped after two seconds and written as "hang".
//
// GNU General Public License version 3 or later, as the KiCad code it is linked with.

#include <transline/c_microstrip.h>
#include <transline/c_stripline.h>
#include <transline/coplanar.h>
#include <transline/microstrip.h>
#include <transline/stripline.h>
#include <transline/transline.h>
#include <transline_calculations/coupled_microstrip.h>
#include <transline_calculations/coupled_stripline.h>
#include <transline_calculations/microstrip.h>
#include <transline_calculations/stripline.h>
#include <transline_calculations/units.h>

#include <csetjmp>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unistd.h>
#include <vector>

// ---- The dialog KiCad's classes read and write ----

static double     g_property[DUMMY_PRM + 1];
static int        g_level[DUMMY_PRM + 1];
static bool       g_written[DUMMY_PRM + 1];
static double     g_result[16];
static int        g_resultCount;
static int        g_selected = UNKNOWN_ID;
static TRANSLINE* g_line = nullptr;

void SetPropertyInDialog( enum PRMS_ID aPrmId, double value )
{
    if( aPrmId >= 0 && aPrmId < DUMMY_PRM )
    {
        g_property[aPrmId] = value;
        g_written[aPrmId] = true;
    }
}

void SetResultInDialog( int, const char* )
{
}

void SetResultInDialog( int aLineNumber, double aValue, const char* )
{
    if( aLineNumber >= 0 && aLineNumber < 16 )
    {
        g_result[aLineNumber] = aValue;

        if( aLineNumber >= g_resultCount )
            g_resultCount = aLineNumber + 1;
    }
}

double GetPropertyInDialog( enum PRMS_ID aPrmId )
{
    return aPrmId >= 0 && aPrmId < DUMMY_PRM ? g_property[aPrmId] : 0.0;
}

bool IsSelectedInDialog( enum PRMS_ID aPrmId )
{
    return aPrmId == g_selected;
}

void SetPropertyBgColorInDialog( enum PRMS_ID aPrmId, const KIGFX::COLOR4D* aCol )
{
    if( aPrmId < 0 || aPrmId >= DUMMY_PRM || !g_line )
        return;

    g_level[aPrmId] = aCol == &g_line->warnCol ? TRANSLINE_WARNING : aCol == &g_line->errCol ? TRANSLINE_ERROR : TRANSLINE_OK;
}

// ---- Random numbers, the same on every machine ----

static uint64_t g_seed = 0x9E3779B97F4A7C15ull;

static uint64_t next()
{
    g_seed ^= g_seed >> 12;
    g_seed ^= g_seed << 25;
    g_seed ^= g_seed >> 27;
    return g_seed * 0x2545F4914F6CDD1Dull;
}

/// A number from 0 up to 1
static double unit()
{
    return ( next() >> 11 ) * ( 1.0 / 9007199254740992.0 );
}

static double between( double a, double b )
{
    return a + ( b - a ) * unit();
}

/// Between a and b, as likely in each decade
static double logBetween( double a, double b )
{
    return a * pow( b / a, unit() );
}

static bool chance( double p )
{
    return unit() < p;
}

// ---- Writing ----

static std::string bits( double v )
{
    uint64_t u;
    memcpy( &u, &v, sizeof u );
    char buf[32];
    snprintf( buf, sizeof buf, "\"%016llx\"", (unsigned long long) u );
    return buf;
}

static const char* prmName( int id )
{
    switch( id )
    {
    case EPSILONR_PRM:                 return "epsilonR";
    case TAND_PRM:                     return "tanD";
    case RHO_PRM:                      return "rho";
    case H_PRM:                        return "h";
    case TWISTEDPAIR_TWIST_PRM:        return "twistedPairTwist";
    case H_T_PRM:                      return "hT";
    case STRIPLINE_A_PRM:              return "striplineA";
    case T_PRM:                        return "t";
    case ROUGH_PRM:                    return "rough";
    case MUR_PRM:                      return "muR";
    case TWISTEDPAIR_EPSILONR_ENV_PRM: return "twistedPairEpsilonREnv";
    case MURC_PRM:                     return "muRC";
    case FREQUENCY_PRM:                return "frequency";
    case Z0_PRM:                       return "z0";
    case Z0_E_PRM:                     return "z0E";
    case Z0_O_PRM:                     return "z0O";
    case ANG_L_PRM:                    return "angL";
    case PHYS_WIDTH_PRM:               return "physWidth";
    case PHYS_DIAM_IN_PRM:             return "physDiamIn";
    case PHYS_S_PRM:                   return "physS";
    case PHYS_DIAM_OUT_PRM:            return "physDiamOut";
    case PHYS_LEN_PRM:                 return "physLen";
    default:                           return "?";
    }
}

static sigjmp_buf g_hang;

static void onAlarm( int )
{
    siglongjmp( g_hang, 1 );
}

static bool g_first = true;

static void begin()
{
    printf( g_first ? "\n" : ",\n" );
    g_first = false;
}

// ---- The PCB Calculator's lines ----

static const char* const lineKinds[] = { "microstrip", "coupledMicrostrip", "stripline", "coupledStripline", "coplanar",
                                         "groundedCoplanar" };

static TRANSLINE* makeLine( int kind )
{
    switch( kind )
    {
    case 0:  return new MICROSTRIP_UI();
    case 1:  return new C_MICROSTRIP();
    case 2:  return new STRIPLINE_UI();
    case 3:  return new C_STRIPLINE();
    case 4:  return new COPLANAR();
    default: return new GROUNDEDCOPLANAR();
    }
}

/// A line's fields, at random: mostly what a board has, now and then what is out at its edges
static void randomFields( int kind )
{
    for( int i = 0; i <= DUMMY_PRM; ++i )
        g_property[i] = 0.0;

    const double mm = 1e-3, um = 1e-6;
    const double h = logBetween( 0.05 * mm, 3.2 * mm );
    const double t = chance( 0.1 ) ? 0.0 : between( 5 * um, 105 * um );

    g_property[EPSILONR_PRM] = chance( 0.03 ) ? 1.0 : between( 1.5, 12.0 );
    g_property[TAND_PRM] = chance( 0.1 ) ? 0.0 : between( 0.0001, 0.05 );
    g_property[RHO_PRM] = between( 1.5e-8, 1.3e-7 );
    g_property[H_PRM] = h;
    g_property[H_T_PRM] = chance( 0.5 ) ? 1e20 : h * logBetween( 0.5, 60.0 );
    g_property[T_PRM] = t;
    g_property[ROUGH_PRM] = chance( 0.5 ) ? 0.0 : between( 0.0, 3 * um );
    g_property[MUR_PRM] = chance( 0.8 ) ? 1.0 : between( 1.0, 5.0 );
    g_property[MURC_PRM] = chance( 0.9 ) ? 1.0 : between( 1.0, 3.0 );
    g_property[FREQUENCY_PRM] = logBetween( 1e6, 3e10 );
    g_property[PHYS_WIDTH_PRM] = logBetween( 0.05 * mm, 5 * mm );
    g_property[PHYS_S_PRM] = logBetween( 0.05 * mm, 3 * mm );
    g_property[PHYS_LEN_PRM] = between( 1 * mm, 200 * mm );
    g_property[Z0_PRM] = between( 15.0, 180.0 );
    g_property[Z0_O_PRM] = between( 20.0, 100.0 );
    g_property[Z0_E_PRM] = g_property[Z0_O_PRM] * between( 1.05, 3.0 );
    g_property[ANG_L_PRM] = between( 0.1, 6.0 );

    if( kind == 2 )
    {
        // a stripline's planes further apart than its track is thick, the track somewhere between (now and then not)
        g_property[H_PRM] = h + t;
        g_property[STRIPLINE_A_PRM] = chance( 0.05 ) ? h * between( 0.9, 1.2 ) : h * between( 0.1, 0.9 );
    }

    // now and then a field nothing can be made of
    if( chance( 0.02 ) )
    {
        static const int ids[] = { EPSILONR_PRM, H_PRM, T_PRM, FREQUENCY_PRM, PHYS_WIDTH_PRM, PHYS_S_PRM, Z0_PRM, RHO_PRM };
        g_property[ids[next() % 8]] = chance( 0.5 ) ? 0.0 : -1.0;
    }
}

static void lineCase( int kind )
{
    randomFields( kind );

    const bool synthesize = chance( 0.5 );
    const bool gap = kind >= 4 && chance( 0.5 );
    g_selected = gap ? PHYS_S_PRM : PHYS_WIDTH_PRM;

    begin();
    printf( "{\"line\":\"%s\",\"op\":\"%s\",\"gap\":%s,\"fields\":{", lineKinds[kind], synthesize ? "synthesize" : "analyze",
            gap ? "true" : "false" );

    for( int i = 0; i < DUMMY_PRM; ++i )
        printf( "%s\"%s\":%s", i ? "," : "", prmName( i ), bits( g_property[i] ).c_str() );

    printf( "}" );

    for( int i = 0; i <= DUMMY_PRM; ++i )
    {
        g_level[i] = TRANSLINE_OK;
        g_written[i] = false;
    }

    g_resultCount = 0;

    TRANSLINE* line = makeLine( kind );
    g_line = line;
    bool hang = false;

    if( sigsetjmp( g_hang, 1 ) == 0 )
    {
        alarm( 2 );

        if( synthesize )
            line->synthesize();
        else
            line->analyze();

        alarm( 0 );
    }
    else
    {
        hang = true;
    }

    if( hang )
    {
        // (the line is left as it is: it was stopped in the middle of its work)
        printf( ",\"hang\":true}" );
        g_line = nullptr;
        return;
    }

    printf( ",\"written\":{" );
    bool any = false;

    for( int i = 0; i < DUMMY_PRM; ++i )
    {
        if( g_written[i] )
        {
            printf( "%s\"%s\":%s", any ? "," : "", prmName( i ), bits( g_property[i] ).c_str() );
            any = true;
        }
    }

    printf( "},\"results\":[" );

    for( int i = 0; i < g_resultCount; ++i )
        printf( "%s%s", i ? "," : "", bits( g_result[i] ).c_str() );

    printf( "],\"levels\":{" );
    any = false;

    for( int i = 0; i < DUMMY_PRM; ++i )
    {
        if( g_level[i] != TRANSLINE_OK )
        {
            printf( "%s\"%s\":%d", any ? "," : "", prmName( i ), g_level[i] );
            any = true;
        }
    }

    printf( "}}" );
    g_line = nullptr;
    delete line;
}

// ---- The Board Setup's tuning profiles ----

using TP = TRANSLINE_PARAMETERS;

/// PANEL_SETUP_TUNING_PROFILE_INFO::RHO and calculateSkinDepth
static constexpr double RHO = 1.72e-8;

static double calculateSkinDepth( const double aFreq, const double aMurc, const double aSigma )
{
    return 1.0 / sqrt( M_PI * aFreq * aMurc * TRANSLINE_CALCULATIONS::MU0 * aSigma );
}

/// CALCULATION_BOARD_PARAMETERS
struct BOARD_PARAMETERS
{
    double DielectricConstant;
    double TopDielectricLayerThickness;
    double BottomDielectricLayerThickness;
    double SignalLayerThickness;
    double LossTangent;
};

static const char* const profileKinds[] = { "microstrip", "stripline", "coupledMicrostrip", "coupledStripline" };
static const char* const calculations[] = { "width", "gap", "delay" };

static void writeResult( const char* name, std::unordered_map<TP, std::pair<double, TRANSLINE_STATUS>>& results, TP param,
                         bool first = false )
{
    const bool has = results.count( param ) > 0;
    printf( "%s\"%s\":{\"value\":%s,\"status\":%d}", first ? "" : ",", name, bits( has ? results[param].first : 0.0 ).c_str(),
            has ? static_cast<int>( results[param].second ) : 0 );
}

static void profileCase( int kind )
{
    const double mm = 1e-3, um = 1e-6;
    BOARD_PARAMETERS board;
    board.DielectricConstant = between( 2.0, 10.0 );
    board.TopDielectricLayerThickness = logBetween( 0.06 * mm, 1.6 * mm );
    board.BottomDielectricLayerThickness = logBetween( 0.06 * mm, 1.6 * mm );
    board.SignalLayerThickness = between( 9 * um, 105 * um );
    board.LossTangent = between( 0.0, 0.04 );

    const bool differential = kind >= 2;
    const double targetZ = differential ? between( 60.0, 140.0 ) : between( 25.0, 110.0 );
    // (a single track's width, or its delay at a width; a pair's width at a gap, its gap at a width, or its delay)
    const int calculation = differential ? static_cast<int>( next() % 3 ) : ( chance( 0.7 ) ? 0 : 2 );
    // (whole nanometres, as the page's grid holds them)
    const int widthIU = static_cast<int>( logBetween( 0.07, 2.0 ) * 1e6 );
    const int gapIU = static_cast<int>( logBetween( 0.07, 1.0 ) * 1e6 );

    begin();
    printf( "{\"profile\":\"%s\",\"calculation\":\"%s\",\"er\":%s,\"top\":%s,\"bottom\":%s,\"signal\":%s,\"lossTangent\":%s,"
            "\"targetZ\":%s,\"width\":%d,\"gap\":%d",
            profileKinds[kind], calculations[calculation], bits( board.DielectricConstant ).c_str(),
            bits( board.TopDielectricLayerThickness ).c_str(), bits( board.BottomDielectricLayerThickness ).c_str(),
            bits( board.SignalLayerThickness ).c_str(), bits( board.LossTangent ).c_str(), bits( targetZ ).c_str(), widthIU,
            gapIU );

    MICROSTRIP         microstrip;
    STRIPLINE          stripline;
    COUPLED_MICROSTRIP coupledMicrostrip;
    COUPLED_STRIPLINE  coupledStripline;

    if( sigsetjmp( g_hang, 1 ) != 0 )
    {
        printf( ",\"hang\":true}" );
        return;
    }

    alarm( 2 );

    // (IUTomm( x ) / 1000.0, as the page takes a width or a gap from its grid)
    const double width = ( widthIU / 1e6 ) / 1000.0;
    const double gap = ( gapIU / 1e6 ) / 1000.0;

    if( kind == 0 )
    {
        if( calculation == 0 )
            microstrip.SetParameter( TP::PHYS_WIDTH, 0.001 );
        else
            microstrip.SetParameter( TP::PHYS_WIDTH, width );

        microstrip.SetParameter( TP::SIGMA, 1.0 / RHO );
        microstrip.SetParameter( TP::EPSILON_EFF, 1.0 );
        microstrip.SetParameter( TP::SKIN_DEPTH, calculateSkinDepth( 1.0, 1.0, 1.0 / RHO ) );
        microstrip.SetParameter( TP::EPSILONR, board.DielectricConstant );
        microstrip.SetParameter( TP::H_T, 1e+20 );
        microstrip.SetParameter( TP::H, board.TopDielectricLayerThickness );
        microstrip.SetParameter( TP::T, board.SignalLayerThickness );
        microstrip.SetParameter( TP::Z0, targetZ );
        microstrip.SetParameter( TP::FREQUENCY, 1000000000.0 );
        microstrip.SetParameter( TP::ROUGH, 0 );
        microstrip.SetParameter( TP::TAND, board.LossTangent );
        microstrip.SetParameter( TP::PHYS_LEN, 10 );
        microstrip.SetParameter( TP::MUR, 1 );
        microstrip.SetParameter( TP::MURC, 1 );
        microstrip.SetParameter( TP::ANG_L, 1 );

        if( calculation == 0 )
            microstrip.Synthesize( SYNTHESIZE_OPTS::DEFAULT );
        else
            microstrip.Analyse();

        auto& results = calculation == 0 ? microstrip.GetSynthesisResults() : microstrip.GetAnalysisResults();
        alarm( 0 );
        printf( ",\"results\":{" );
        writeResult( "physWidth", results, TP::PHYS_WIDTH, true );
        writeResult( "unitPropDelay", results, TP::UNIT_PROP_DELAY );
        printf( "}}" );
    }
    else if( kind == 1 )
    {
        if( calculation == 0 )
            stripline.SetParameter( TP::PHYS_WIDTH, 0.001 );
        else
            stripline.SetParameter( TP::PHYS_WIDTH, width );

        stripline.SetParameter( TP::SKIN_DEPTH, calculateSkinDepth( 1.0, 1.0, 1.0 / RHO ) );
        stripline.SetParameter( TP::EPSILONR, board.DielectricConstant );
        stripline.SetParameter( TP::T, board.SignalLayerThickness );
        stripline.SetParameter( TP::STRIPLINE_A, board.TopDielectricLayerThickness );
        stripline.SetParameter( TP::H, board.TopDielectricLayerThickness + board.SignalLayerThickness
                                               + board.BottomDielectricLayerThickness );
        stripline.SetParameter( TP::Z0, targetZ );
        stripline.SetParameter( TP::PHYS_LEN, 1.0 );
        stripline.SetParameter( TP::FREQUENCY, 1000000000.0 );
        stripline.SetParameter( TP::TAND, board.LossTangent );
        stripline.SetParameter( TP::ANG_L, 1.0 );
        stripline.SetParameter( TP::SIGMA, 1.0 / RHO );
        stripline.SetParameter( TP::MURC, 1 );

        if( calculation == 0 )
            stripline.Synthesize( SYNTHESIZE_OPTS::DEFAULT );
        else
            stripline.Analyse();

        auto& results = calculation == 0 ? stripline.GetSynthesisResults() : stripline.GetAnalysisResults();
        alarm( 0 );
        printf( ",\"results\":{" );
        writeResult( "physWidth", results, TP::PHYS_WIDTH, true );
        writeResult( "unitPropDelay", results, TP::UNIT_PROP_DELAY );
        printf( "}}" );
    }
    else
    {
        // (the width when the gap is asked for and when the delay is; the gap when the width is and when the delay is)
        const double w = calculation == 0 ? 0.0 : width;
        const double g = calculation == 1 ? 0.0 : gap;
        TRANSLINE_CALCULATION_BASE* calc;

        if( kind == 2 )
        {
            calc = &coupledMicrostrip;
            calc->SetParameter( TP::Z0_E, targetZ / 2.0 );
            calc->SetParameter( TP::Z0_O, targetZ / 2.0 );
            calc->SetParameter( TP::Z_DIFF, targetZ );
            calc->SetParameter( TP::PHYS_WIDTH, w );
            calc->SetParameter( TP::PHYS_S, g );
            calc->SetParameter( TP::EPSILONR, board.DielectricConstant );
            calc->SetParameter( TP::PHYS_LEN, 10 );
            calc->SetParameter( TP::H, board.TopDielectricLayerThickness );
            calc->SetParameter( TP::T, board.SignalLayerThickness );
            calc->SetParameter( TP::H_T, 1e+20 );
            calc->SetParameter( TP::FREQUENCY, 1000000000.0 );
            calc->SetParameter( TP::MURC, 1 );
            calc->SetParameter( TP::SKIN_DEPTH, calculateSkinDepth( 1.0, 1.0, 1.0 / RHO ) );
            calc->SetParameter( TP::SIGMA, 1.0 / RHO );
            calc->SetParameter( TP::ROUGH, 0 );
            calc->SetParameter( TP::TAND, board.LossTangent );
            calc->SetParameter( TP::ANG_L, 1 );
        }
        else
        {
            calc = &coupledStripline;
            calc->SetParameter( TP::Z0_E, targetZ / 2.0 );
            calc->SetParameter( TP::Z0_O, targetZ / 2.0 );
            calc->SetParameter( TP::Z_DIFF, targetZ );
            calc->SetParameter( TP::PHYS_WIDTH, w );
            calc->SetParameter( TP::PHYS_S, g );
            calc->SetParameter( TP::T, board.SignalLayerThickness );
            calc->SetParameter( TP::H, board.TopDielectricLayerThickness + board.SignalLayerThickness
                                               + board.BottomDielectricLayerThickness );
            calc->SetParameter( TP::EPSILONR, board.DielectricConstant );
            calc->SetParameter( TP::SKIN_DEPTH, calculateSkinDepth( 1.0, 1.0, 1.0 / RHO ) );
            calc->SetParameter( TP::PHYS_LEN, 1.0 );
            calc->SetParameter( TP::FREQUENCY, 1000000000.0 );
            calc->SetParameter( TP::ANG_L, 1.0 );
            calc->SetParameter( TP::SIGMA, 1.0 / RHO );
            calc->SetParameter( TP::MURC, 1 );
        }

        switch( calculation )
        {
        case 0:  calc->Synthesize( SYNTHESIZE_OPTS::FIX_SPACING ); break;
        case 1:  calc->Synthesize( SYNTHESIZE_OPTS::FIX_WIDTH ); break;
        default: calc->Analyse(); break;
        }

        auto& results = calculation == 2 ? calc->GetAnalysisResults() : calc->GetSynthesisResults();
        alarm( 0 );
        printf( ",\"results\":{" );
        writeResult( "physWidth", results, TP::PHYS_WIDTH, true );
        writeResult( "physS", results, TP::PHYS_S );
        writeResult( "unitPropDelayOdd", results, TP::UNIT_PROP_DELAY_ODD );
        writeResult( "z0O", results, TP::Z0_O );
        writeResult( "zDiff", results, TP::Z_DIFF );
        printf( "}}" );
    }
}

int main( int argc, char** argv )
{
    const int count = argc > 1 ? atoi( argv[1] ) : 100;

    if( argc > 2 )
        g_seed ^= strtoull( argv[2], nullptr, 10 ) * 0xD6E8FEB86659FD93ull;

    signal( SIGALRM, onAlarm );
    printf( "[" );

    for( int kind = 0; kind < 6; ++kind )
    {
        for( int i = 0; i < count; ++i )
            lineCase( kind );
    }

    for( int kind = 0; kind < 4; ++kind )
    {
        for( int i = 0; i < count; ++i )
            profileCase( kind );
    }

    printf( "\n]\n" );
    return 0;
}
